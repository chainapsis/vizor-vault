#ifndef VAULT_MOBILE_H
#define VAULT_MOBILE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VaultMobileBuffer {
  uint8_t *data;
  size_t len;
} VaultMobileBuffer;

VaultMobileBuffer vault_mobile_call(const uint8_t *input, size_t len);
void vault_mobile_free(VaultMobileBuffer buffer);

/* Current native-selected protocol network: mainnet = 1, testnet = 2. */
uint32_t vault_signer_network(void);
/* Public core metadata. UTF-8; free the result with vault_mobile_free. */
VaultMobileBuffer vault_supported_network_upgrade_name(void);
/* Type-only SDK classification; never a signing/admission grant. */
typedef enum VaultUrMessageType {
  VAULT_UR_UNKNOWN = 0, VAULT_UR_ACCOUNT = 1,
  VAULT_UR_SIGN_REQUEST = 2, VAULT_UR_SIGN_RESPONSE = 3,
  VAULT_UR_ROUND_REQUEST = 4, VAULT_UR_ROUND_RESPONSE = 5,
  VAULT_UR_BATCH_REQUEST = 6, VAULT_UR_BATCH_RESPONSE = 7,
  VAULT_UR_UNSUPPORTED_PROTOCOL = 8
} VaultUrMessageType;
/* Fixed local refusal statuses; never serialized as response QR data. */
enum { VAULT_STATUS_UNSUPPORTED_REQUEST = 22, VAULT_STATUS_UNSUPPORTED_VERSION = 23,
       VAULT_STATUS_ROUND_CONTINUATION_UNAVAILABLE = 26 };
uint32_t vault_ur_message_type(const uint8_t *fragment, size_t len);

/* Direct native custody only. These values never cross a Flutter channel. */
typedef struct VaultNativeToken {
  uint8_t bytes[32];
} VaultNativeToken;

/* One process defaults to Mainnet. Switching never changes QR NetworkId bytes. */
typedef struct VaultNetworkStateResult {
  uint32_t status;
  uint32_t network;
  uint64_t epoch;
} VaultNetworkStateResult;
typedef struct VaultNetworkSwitchResult {
  uint32_t status;
  VaultNativeToken token;
  uint32_t requires_read;
} VaultNetworkSwitchResult;
VaultNetworkStateResult vault_network_state(void);
/* Native platform only, after confirmed empty custody and complete cleanup. */
uint32_t vault_network_wallet_removed(void);
uint32_t vault_network_bind_current(const uint8_t *generation, size_t len);
VaultNetworkSwitchResult vault_network_switch_begin(
    uint32_t target, const uint8_t *generation, size_t len);
uint32_t vault_network_switch_prepare(
    VaultNativeToken token, const uint8_t *payload, size_t len);
uint32_t vault_network_switch_commit(VaultNativeToken token);
uint32_t vault_network_switch_cancel(VaultNativeToken token);
/* Exact native route after keyless preflight: 0 unknown, 1 single spend,
 * 4 independent transaction batch; rounds have their closed owner API.
 * The token is an owned handle/lease, never inferred by byte size. */
uint32_t vault_request_profile(VaultNativeToken token);

typedef struct VaultNativeBinding {
  VaultNativeToken handle;
  uint8_t request_digest[32];
  uint8_t review_hash[32];
  uint8_t effect_hash[32];
} VaultNativeBinding;

/* Disjoint complete independent-transaction batch binding. There is no
 * synthetic parent request digest or effect hash. */
typedef struct VaultNativeBatchBinding {
  VaultNativeToken handle;
  uint8_t batch_digest[32];
  uint8_t review_hash[32];
} VaultNativeBatchBinding;

/* Native-reviewed batch facts and immutable observed approval binding. */
typedef struct VaultIndependentBatchReviewResult {
  uint32_t status;
  VaultNativeBatchBinding binding;
  VaultMobileBuffer review_json;
} VaultIndependentBatchReviewResult;
VaultIndependentBatchReviewResult vault_custody_independent_batch_review(
    VaultNativeToken handle);

/* Status: 0 ok, 1 invalid input, 2 invalid handle, 3 binding mismatch,
 * 4 pending, 5 expired, 6 invalid lease, 7 unavailable, 8 operation failed,
 * 9 internal, 10 response limit, 11 selected transaction network mismatch,
 * 13 scan/preflight resource limit (the matched scan owner is discarded),
 * 14 process viewing identity unavailable, 15 stale viewing generation/install,
 * 16 passphrase entries differ after standard NFKD normalization,
 * 17 fewer than 50 physical dice rolls, 18 a dice face exceeds 30 percent,
 * 19 unsupported Sapling spend or output (the matched scan owner is discarded),
 * 20 NU7 expiry precedes network activation (no signing authority is granted),
 * 21 local one-time input verification is disabled,
 * 22 unsupported typed request, 23 unsupported typed message version,
 * 24 backup mismatch (same draft pending), 25 backup exhausted (exact draft erased),
 * 26 continuation requires a signing owner that this phone already closed.
 * 11 describes request/selection mismatch, never corrupt custody.
 * Failure outputs are empty/zero. */
typedef struct VaultNativeLeaseResult {
  uint32_t status;
  VaultNativeToken lease;
} VaultNativeLeaseResult;

/* Authoritative process policy for newly admitted QR exchanges. Kinds:
 * 1 timed, 2 untimed. Revision starts at 1 and changes only when the kind
 * changes. Existing exchanges retain their captured lifetime. */
typedef struct VaultQrLifetimePolicyResult {
  uint32_t status;
  uint32_t lifetime_kind;
  uint64_t revision;
} VaultQrLifetimePolicyResult;
// enabled must be 0 or 1; returns the existing native status code.
uint32_t vault_one_time_address_verification_policy_set(uint32_t enabled);

VaultQrLifetimePolicyResult vault_qr_lifetime_policy(void);
VaultQrLifetimePolicyResult vault_qr_lifetime_policy_set(uint32_t lifetime_kind);

typedef struct VaultQrLifetimeLeaseResult {
  uint32_t status;
  VaultNativeToken lease;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultQrLifetimeLeaseResult;

typedef struct VaultNativeFinishResult {
  uint32_t status;
  VaultMobileBuffer response;
} VaultNativeFinishResult;

/* Direct-native multi-wallet custody only. Eight u32-BE-length-prefixed fields:
 * root, document, counter, PIN, material, boot[16]+milliseconds[8], token[32], kind.
 * No field/result may enter Flutter/JSON/logs. Return packet: outcome u32 BE,
 * wait u64 BE, token[32], then counter/document/extra as u32-BE-length fields.
 * Commands: 0 root,1 empty,2 reserve,3 probe,4 durable ACK,5 fresh read,6 lock,7 hint,
 * 8 validate root/document,9 reserved (production rejects it),10 cancel exact authority,
 * 11 selected presentation cache,12 fresh-root presentation write,13 selection binding,
 * 14 stage draft addition (consume original draft only after exact durable ACK),
 * 15 selected session epoch,16 capacity,17 transfer setup authority,18 claim setup,
 * 19 selected wallet-start height preview.
 * Command 8 optionally validates counter field 2 with clock field 5 before reconciliation.
 * Outcome: 0 ok,1 mismatch,2 unavailable PIN,3 full,4 delay,5 storage,6 stale,
 * 7 pending (never user success),8 invalid input. Free with vault_mobile_free.
 * Kind: 1 unlock,3 old PIN,4 new PIN,5 selected-wallet delete,6 check new PIN.
 * Command 14: root,document,counter,answers6-or-empty,draft-token32,empty,
 * checked-addition-token32,origin(1 created/dice or 2 restored)+YYYY-MM[7]+
 * wallet-start-kind[1]+value[4] BE (exactly 13 bytes). Explicit choice is restored only.
 * Creation uses14, not a consuming material export before durable write.
 * Command 11 extra: slot plaintext bytes 32..178 (146 bytes, no entropy),
 * followed by the selected session epoch (8-byte little-endian; total 154).
 * Relative byte 141 is start kind; 142..146 is its BE u32; 146..154 is session.
 * Command 19: only field 6=session8; OK extra is empty or a 4-byte BE height.
 * No token, document, checkpoint, protected read or PIN reservation is produced.
 * Command 12 field 6 must equal the editor-captured selected session epoch.
 * Command 15: selected session epoch only (8-byte little-endian); no input fields.
 * These process-local epochs are not wallet IDs and do not survive Lock/reopen.
 * Command 12 fields: root,document,counter,empty,name UTF8,clock,session8,avatar byte.
 * Its clock is required only for conservative recovery of an absent auxiliary counter.
 * Command 13 extra: store id[16] + selected wallet id[16], never other slots.
 * Native owner persists reservation before probe and both staged files before ACK.
 * Existing document/counter bytes must be supplied from post-fsync readback. */
/* Command 10 field 1 may contain exact original-document readback evidence.
 * Native may supply it ONLY while the same action owner and file single-writer
 * fence prove the custody document is unchanged. Rust compares it to the exact
 * pre-candidate document. It settles no counter/refund. Empty/mismatching evidence
 * preserves conservative Lock+storage for a possibly persisted change/removal. */
VaultNativeFinishResult vault_wallet_call(uint32_t command, const uint8_t *input, size_t len);

VaultNativeLeaseResult vault_native_begin(VaultNativeBinding binding);
VaultNativeLeaseResult vault_native_begin_independent_batch(
    VaultNativeBatchBinding binding);
uint32_t vault_native_status(VaultNativeToken lease);
typedef struct VaultNativeRollbackResult {
  uint32_t status;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultNativeRollbackResult;
/* Recovers the exact reviewed request only while this lease still owns the
 * authorizing phase. The lease is consumed and cannot be reused. */
VaultNativeRollbackResult vault_native_rollback(VaultNativeToken lease);
/* Exact originating request handle, never an authentication lease. */
uint32_t vault_native_cancel_handle(VaultNativeToken handle);
/* Terminal reason: 1 cancellation, 2 denied, 3 unavailable. Also discards the
 * exact completed-response lease; it cannot authorize or re-sign anything. */
uint32_t vault_native_abort(VaultNativeToken lease, uint32_t reason);
/* Borrowed canonical protected vault payload, exactly 80 bytes. No raw seed.
 * Caller clears its plaintext after
 * return. Success is canonical response CBOR; free with vault_mobile_free. */
VaultNativeFinishResult vault_native_finish(VaultNativeToken lease,
                                        const uint8_t *input, size_t len);

typedef struct VaultNativeDisplayResult {
  uint32_t status;
  VaultMobileBuffer display;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultNativeDisplayResult;
/* Exact completed lease and canonical typed response CBOR, borrowed and
 * structurally capped at 70 KiB. No signing or key access. Single and batch
 * responses must fit at most 12 400-byte QR fragments before approval.
 * Success returns bounded QR-matrix JSON; free display once
 * with vault_mobile_free and erase caller-owned CBOR.
 * Wrong input/lease/hash preserves ownership. Post-admission failure aborts
 * only this lease; repeated rendering cannot restart signing or presentation. */
VaultNativeDisplayResult vault_native_render_response(VaultNativeToken lease,
                                                   const uint8_t *input, size_t len);

/* Closed native signing-round intake. Admission creates the scan capability in
 * Rust with explicit native policy and limits; this ABI exposes no defaults. */
typedef struct VaultRoundScanResult {
  uint32_t status;
  VaultNativeToken scan;
  uint32_t unique_fragments;
  uint32_t expected_fragments;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
  uint32_t frame_state; /* 0 ordinary begin, 1 incomplete, 2 duplicate, 3 request ready, 4 final replay-or-replacement begin */
} VaultRoundScanResult;

typedef struct VaultRoundScanStatusResult {
  uint32_t status;
  uint32_t phase; /* 1 collecting, 2 receiving, 3 camera stop, 4 hidden ack, 5 preparing */
  uint32_t unique_fragments;
  uint32_t expected_fragments;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundScanStatusResult;

typedef struct VaultRoundHiddenResult {
  uint32_t status;
  VaultNativeToken hidden;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundHiddenResult;

typedef struct VaultRoundResponseHandle {
  VaultNativeToken display;
  VaultNativeToken acknowledgement;
} VaultRoundResponseHandle;

typedef struct VaultRoundHiddenAcknowledgeResult {
  uint32_t status;
  uint32_t outcome; /* 1 reviewed, 2 replay, 3 reviewed replacement */
  VaultNativeToken review;
  VaultNativeToken request_retire;
  VaultNativeToken terminal_cancel;
  VaultRoundResponseHandle response;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundHiddenAcknowledgeResult;

typedef struct VaultRoundReviewResult {
  uint32_t status;
  VaultNativeToken review;
  uint8_t review_binding[32];
  VaultMobileBuffer review_json;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundReviewResult;

typedef struct VaultRoundLeaseResult {
  uint32_t status;
  VaultNativeToken lease;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundLeaseResult;

typedef struct VaultRoundResponseResult {
  uint32_t status;
  VaultRoundResponseHandle response;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundResponseResult;

typedef struct VaultRoundDisplayResult {
  uint32_t status;
  VaultMobileBuffer metadata_json;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundDisplayResult;

typedef struct VaultRoundFrameResult {
  uint32_t status;
  VaultMobileBuffer modules; /* mutable ASCII bytes, each 0x30 or 0x31 */
  uint32_t index;
  uint32_t frame_count;
  uint32_t side;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultRoundFrameResult;

typedef struct VaultRoundDeliveryResult {
  uint32_t status;
  uint32_t delivery_state; /* 4 lost */
} VaultRoundDeliveryResult;

VaultRoundScanResult vault_custody_round_scan_begin(void);
VaultRoundScanResult vault_round_scan_frame(VaultNativeToken scan,
    const uint8_t *fragment, size_t len);
VaultRoundScanStatusResult vault_round_scan_status(VaultNativeToken scan);
VaultRoundHiddenResult vault_round_camera_stopped(VaultNativeToken scan);
VaultRoundHiddenAcknowledgeResult vault_round_acknowledge_hidden(VaultNativeToken hidden);
uint32_t vault_round_cancel_intake(VaultNativeToken scan);
VaultRoundReviewResult vault_custody_round_review(VaultNativeToken review);
VaultRoundLeaseResult vault_round_approve(VaultNativeToken review,
                                        const uint8_t *observed_binding,
                                        size_t observed_len);
VaultNativeRollbackResult vault_round_rollback(VaultNativeToken lease);
VaultRoundResponseResult vault_custody_round_finish(VaultNativeToken lease,
                                                const uint8_t *protected_record,
                                                size_t len);
VaultRoundDisplayResult vault_round_redisplay(VaultRoundResponseHandle response);
VaultRoundFrameResult vault_round_response_frame(VaultRoundResponseHandle response,
                                                uint32_t index);
VaultRoundDeliveryResult vault_round_mark_delivery_lost(VaultRoundResponseHandle response);
uint32_t vault_round_conceal_request(VaultNativeToken request_retire);
uint32_t vault_round_terminal_cancel(VaultNativeToken terminal_cancel);

/* One neutral camera owner transferred exactly once into address verification
 * or round-zero request intake. Adoption preserves the original native QR
 * lifetime, returns a fresh selected token, and invalidates the neutral token.
 * Invalid coarse input leaves neutral ownership live. Round adoption replays
 * the supplied first fragment once and returns post-replay frame_state 1, 2 or
 * 3; it does not acknowledge camera stop or hidden presentation. */
VaultQrLifetimeLeaseResult vault_unified_scan_begin(void);
VaultQrLifetimeLeaseResult vault_unified_scan_adopt_address(
    VaultNativeToken neutral, const uint8_t *address, size_t len);
VaultRoundScanResult vault_unified_scan_adopt_round(
    VaultNativeToken neutral, const uint8_t *fragment, size_t len);

/* Schema-2 single-transaction path. Scanning is keyless. A complete kind-2
 * message is structurally preflighted before the platform stops and hides the
 * camera, acknowledges that transition, and verifies the review using only
 * the current process viewing identity. Fresh protected retrieval follows
 * approval only. No account, seed, PCZT or blind hash crosses a Flutter
 * channel. Scan, review, signing authentication and response each have
 * separate bounded lifetimes. */
typedef struct VaultSpendScanResult {
  uint32_t status;
  VaultNativeToken handle;
  uint32_t unique_fragments;
  uint32_t expected_fragments;
} VaultSpendScanResult;

typedef struct VaultSpendBinding {
  VaultNativeToken handle;
  uint8_t request_id[32];
  uint8_t request_digest[32];
  uint8_t account_commitment[32];
  uint8_t review_hash[32];
  uint8_t effect_hash[32];
  uint8_t shielded_sighash[32];
} VaultSpendBinding;

typedef struct VaultSpendReviewResult {
  uint32_t status;
  VaultSpendBinding binding;
  VaultMobileBuffer review_json;
} VaultSpendReviewResult;

typedef struct VaultSpendPhaseResult {
  uint32_t status;
  uint32_t phase;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultSpendPhaseResult;

VaultSpendScanResult vault_spend_scan_begin(void);
VaultSpendScanResult vault_spend_scan_frame(VaultNativeToken handle,
    const uint8_t *fragment, size_t len);
/* Exact active handle before approval, or exact lease after approval. Phases:
 * 0 none, 1 scanning, 2 awaiting camera stop, 3 awaiting review,
 * 4 review authentication, 5 review, 6 signing authentication, 7 signing,
 * 8 response. Remaining time is monotonic-deadline based and never renews a
 * phase. */
VaultSpendPhaseResult vault_spend_phase(VaultNativeToken handle_or_lease);
/* Call only after the platform has stopped and hidden the camera. */
uint32_t vault_spend_camera_stopped(VaultNativeToken handle);
/* Uses only the process viewing identity. Success returns bounded, strict
 * schema-2 JSON and its complete immutable native binding. */
VaultSpendReviewResult vault_custody_spend_review(VaultNativeToken handle);
/* Deliberate approval starts a consumed operation. Finish requires another
 * fresh protected retrieval and returns only canonical wire-v1 response CBOR. */
VaultNativeLeaseResult vault_spend_begin(VaultSpendBinding binding);
VaultNativeRollbackResult vault_spend_rollback(VaultNativeToken lease);
VaultNativeFinishResult vault_custody_spend_finish(VaultNativeToken lease,
    const uint8_t *payload, size_t len);
VaultNativeDisplayResult vault_spend_render_response(VaultNativeToken lease,
    const uint8_t *input, size_t len);
uint32_t vault_spend_status(VaultNativeToken lease);
uint32_t vault_spend_abort(VaultNativeToken lease);

/* Native recovery UI only. Creation, restoration, backup editing and dice
 * input are untimed while pending; reset/background clears the exact draft.
 * Final Protect/restore admission starts an authoritative platform action
 * ticket capped at 300 seconds and a separate subordinate Rust confirming
 * clock capped at 300 seconds. Words never cross a Flutter channel. */
VaultNativeFinishResult vault_custody_dictionary(void); /* 2048 public words + LF */
VaultNativeLeaseResult vault_custody_create(void);
/* Optional physical-dice creation. The same untimed pending token continues
 * through preview, roll entry and the ordinary backup-confirmation editor. */
VaultNativeLeaseResult vault_custody_create_dice(void);
/* The raw 32-byte OS base represented reversibly as exactly 24 big-endian
 * BIP39 word indices (48 secret bytes). These are pre-mix recomputation words,
 * not the final wallet backup. */
VaultNativeFinishResult vault_custody_dice_base_words(VaultNativeToken token);
typedef struct VaultDiceMutationResult {
  uint32_t status;
  uint16_t count;
  uint16_t reserved;
} VaultDiceMutationResult;
VaultDiceMutationResult vault_custody_dice_append(VaultNativeToken token,
    uint32_t face);
VaultDiceMutationResult vault_custody_dice_undo(VaultNativeToken token);
/* Status 17 and 18 leave the same draft editable. Success transitions the
 * same untimed pending token to the ordinary backup draft; it does not start
 * a confirming clock or protected-work authority. */
uint32_t vault_custody_dice_finish(VaultNativeToken token);
/* Exactly 24 big-endian u16 English word indices: 48 borrowed secret bytes. */
VaultNativeLeaseResult vault_custody_restore(const uint8_t *input, size_t len);
/* Completes only the exact checksum-validated restore draft. Success returns
 * the same 80-byte SECRET plaintext as backup confirmation. */
VaultNativeFinishResult vault_custody_complete_restore(VaultNativeToken token);
VaultNativeFinishResult vault_custody_words(VaultNativeToken token); /* 48 secret bytes */
VaultNativeFinishResult vault_custody_challenge(VaultNativeToken token); /* 3 positions */
/* Native-only non-consuming backup check: exactly 3 big-endian u16 indices.
 * Status 0 matched, 24 retry (remaining 2/1), 25 exhausted (remaining 0, erased).
 * A correct third attempt is 0/0. Other failures have remaining 0. No payload/free. */
typedef struct VaultBackupCheckResult {
  uint32_t status;
  uint32_t attempts_remaining;
} VaultBackupCheckResult;
VaultBackupCheckResult vault_custody_check_confirmation(VaultNativeToken token,
    const uint8_t *input, size_t len);
/* Three big-endian u16 answers; requires a prior matched creation check.
 * Unchecked admission returns 3 without consuming or starting a work clock.
 * Admitted final transfer consumes the draft even for changed wrong answers.
 * Restored drafts use vault_custody_complete_restore instead.
 * Success returns the 80-byte SECRET plaintext to protect atomically.
 * Free every output with vault_mobile_free and clear native caller copies. */
VaultNativeFinishResult vault_custody_confirm(VaultNativeToken token,
                                        const uint8_t *input, size_t len);
uint32_t vault_custody_abort(VaultNativeToken token);
/* Explicit selected-context account disclosure. Selector 1 is the only
 * operation selector and is not a wire kind. Begin binds the selector, exact
 * 32-byte UI intent, selected viewing generation and one original
 * 120-second deadline, native network epoch and viewing identity. Finish
 * reconstructs canonical CBOR from that viewing-only claim; it accepts no seed,
 * protected record or passphrase. No unavailable-context fallback exists. */
VaultQrLifetimeLeaseResult vault_custody_export_begin(uint32_t kind,
    const uint8_t *intent, size_t intent_len);
VaultNativeFinishResult vault_custody_export_finish(VaultNativeToken lease);
uint32_t vault_custody_export_cancel(VaultNativeToken lease);
/* Native QR renderer for the exact protocol-v1 account map; returns bounded
 * metadata and modules without publishing account CBOR through Dart. */
VaultNativeDisplayResult vault_custody_render_account(
    const uint8_t *input, size_t len);
/* Validate the complete canonical Mainnet custody record. Noncanonical
 * record domains fail; request-network checks are separate. */
uint32_t vault_custody_validate(const uint8_t *input, size_t len);
/* Validate canonical custody before native-selected network derivation:
 * 0 valid, 1 invalid. Grants no request or signing authority. */
uint32_t vault_custody_network_status(const uint8_t *input, size_t len);

/* Native-only phrase viewing, distinct from draft/signing capabilities.
 * Begin is keyless. Fresh protected retrieval is the platform caller's duty.
 * Reserved/deriving work has an original 120-second action deadline. After a
 * successful one-use reveal, the exact owner is untimed until cancellation. */
typedef struct VaultPhraseBeginResult {
  uint32_t status;
  VaultNativeToken handle;
} VaultPhraseBeginResult;
VaultPhraseBeginResult vault_phrase_reveal_begin(void);
/* Caller-owned output avoids returning a secret struct by value. Success writes
 * exactly 24 big-endian u16 English word indices (each <2048). The 48-byte
 * output is exclusively writable during the call, with no concurrent access,
 * and must not overlap the borrowed 80-byte protected payload.
 * Valid output is zeroed before every failure. Null/wrong-size output is never
 * written. Wrong handle/input size preserves the owner; failure after claim
 * consumes it. No seed, full phrase string, or Flutter/JSON getter is exposed.
 * Erase caller output and protected bytes on every path. The platform must
 * suppress late action results, shield and erase displayed words on explicit
 * close or lifecycle/capture retirement, then confirm exact cancellation with
 * status 0, 2 or 5. Revealed ownership has no display timer. */
uint32_t vault_custody_reveal_phrase(VaultNativeToken handle,
    const uint8_t *payload, size_t payload_len, uint8_t *output, size_t output_len);

/* Process viewing identity installation. Prepare derives and stages viewing
 * data but never publishes it. Result 3 means the payload does not match the
 * selected wallet and consumes that install; do not commit or cancel it.
 * The platform clears protected plaintext and releases its storage owner
 * before commit makes the identity available. */
typedef struct VaultViewingInstallResult {
  uint32_t status;
  VaultNativeToken install;
} VaultViewingInstallResult;
VaultViewingInstallResult vault_viewing_install_begin(void);
uint32_t vault_custody_viewing_install_prepare(VaultNativeToken install,
    const uint8_t *payload, size_t len);
uint32_t vault_viewing_install_commit(VaultNativeToken install);
uint32_t vault_viewing_install_cancel(VaultNativeToken install);
uint32_t vault_viewing_invalidate(void);
uint32_t vault_viewing_status(void);

/* Native-only ephemeral BIP39 passphrase viewing context. The two UTF-8
 * entries are NFKD-normalized and compared inside Rust. Prepare consumes the
 * authenticated custody material before staging only viewing identity.
 * Commit keeps the installed base identity for background restoration. */
typedef struct VaultPassphraseContextBeginResult {
  uint32_t status;
  VaultNativeToken context;
} VaultPassphraseContextBeginResult;
typedef struct VaultPassphraseContextCloseResult {
  uint32_t status;
  VaultNativeToken close;
} VaultPassphraseContextCloseResult;
typedef struct VaultPassphraseContextStateResult {
  uint32_t status;
  uint32_t kind; /* 0 unavailable, 1 base, 2 passphrase-derived */
} VaultPassphraseContextStateResult;
VaultPassphraseContextBeginResult vault_passphrase_context_begin(void);
uint32_t vault_passphrase_context_submit(VaultNativeToken context,
    const uint8_t *first, size_t first_len,
    const uint8_t *confirmation, size_t confirmation_len);
uint32_t vault_custody_passphrase_context_prepare(VaultNativeToken context,
    const uint8_t *payload, size_t len);
uint32_t vault_passphrase_context_commit(VaultNativeToken context);
/* Cancel only a pending open; preserve any current base-wallet request.
 * Close is global lock/background cleanup: revoke the selected hidden context
 * (or pending open), cancel the current request, then drain authorization and
 * viewing claims before close_commit reports success. */
uint32_t vault_passphrase_context_cancel(VaultNativeToken context);
VaultPassphraseContextCloseResult vault_passphrase_context_close_begin(void);
uint32_t vault_passphrase_context_close_commit(VaultNativeToken close);
VaultPassphraseContextStateResult vault_passphrase_context_status(void);

/* Viewing only: distinct from a draft token or signing authorization lease.
 * These calls use the installed process identity and perform no protected read. */
typedef struct VaultScanResult {
  uint32_t status;
  VaultNativeToken handle;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} VaultScanResult;
VaultScanResult vault_custody_begin_review_scan(void);
/* Separate bounded 2..4-recipient authority. It shares the immutable owner and
 * v1 wire binding, but is not reachable through the ordinary Flutter route. */
VaultScanResult vault_custody_begin_multiple_recipient_review_scan(
    void);
/* Separate bounded 2..4 independent-transaction batch authority. */
VaultScanResult vault_custody_begin_independent_batch_review_scan(
    void);

/* Bounded address recognition and selected-context verification. Recognition
 * accepts at most 4096 bytes and is network-independent. Verification retains
 * at most 512 exact printable ASCII bytes and uses the installed paired viewing
 * signing-account context without authentication or seed access. */
VaultQrLifetimeLeaseResult vault_address_scan_begin(void);
typedef struct VaultAddressClassificationResult {
  uint32_t status;
  uint32_t category;
  uint32_t detected_network;
  uint32_t address_kind;
  uint32_t receiver_mask;
} VaultAddressClassificationResult;
VaultAddressClassificationResult vault_address_classify_candidate(
    const uint8_t *input, size_t len);
typedef struct VaultAddressVerificationResult {
  uint32_t status;
  uint32_t verdict;
  uint32_t address_kind;
  uint32_t active_network;
  uint32_t detected_network;
  uint32_t receiver_mask;
  uint32_t orchard_state;
  uint32_t transparent_state;
  uint32_t unsupported_mask;
  uint32_t search_limit;
  uint32_t address_len;
  uint8_t original_address[512];
} VaultAddressVerificationResult;
/* Failure fields and the address tail are zero. Wrong-network and unsupported
 * address options are successful domain verdicts, not operational failures.
 * Invalid inputs rejected before claim leave the owner intact. Every platform
 * terminal path must cancel this exact handle and confirm status 0, 2 or 5;
 * unknown cleanup is a sticky custody fault, never a generic reset fallback.
 * The borrowed address remains unchanged for this call; erase owned result
 * copies after use. No UFVK/diversifier index is returned. */
VaultAddressVerificationResult vault_custody_verify_address(VaultNativeToken handle,
    const uint8_t *address, size_t address_len);

/* Adopt the existing neutral capture owner into a single/batch request scan.
 * The SDK locks the actual typed UR family; no synthetic round is created. */
VaultSpendScanResult vault_unified_scan_adopt_spend(
    VaultNativeToken neutral, const uint8_t *fragment, size_t len);

#ifdef __cplusplus
}
#endif

#endif
