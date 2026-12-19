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

/* Shared reset only; all flat request JSON commands are retired. */
VaultMobileBuffer vault_mobile_call(const uint8_t *input, size_t len);
void vault_mobile_free(VaultMobileBuffer buffer);

/* Current native-selected protocol network: mainnet = 1, testnet = 2. */
uint32_t vault_signer_network(void);
/* Public core metadata. UTF-8; free the result with vault_mobile_free. */
VaultMobileBuffer vault_supported_network_upgrade_name(void);
/* Native result statuses. Rust's VaultNativeStatus owns the numbers; they are
 * never serialized as response QR data. */
/* BEGIN generated VaultNativeStatus */
enum {
  VAULT_STATUS_OK = 0,
  VAULT_STATUS_INVALID_INPUT = 1,
  VAULT_STATUS_INVALID_HANDLE = 2,
  VAULT_STATUS_BINDING_MISMATCH = 3,
  VAULT_STATUS_PENDING = 4,
  VAULT_STATUS_EXPIRED = 5,
  VAULT_STATUS_INVALID_LEASE = 6,
  VAULT_STATUS_UNAVAILABLE = 7,
  VAULT_STATUS_SIGNING_FAILED = 8,
  VAULT_STATUS_INTERNAL = 9,
  VAULT_STATUS_RESPONSE_LIMIT = 10,
  VAULT_STATUS_NETWORK_MISMATCH = 11,
  VAULT_STATUS_RESOURCE_LIMIT = 13,
  VAULT_STATUS_VIEWING_UNAVAILABLE = 14,
  VAULT_STATUS_VIEWING_STALE = 15,
  VAULT_STATUS_PASSPHRASE_MISMATCH = 16,
  VAULT_STATUS_UNSUPPORTED_SAPLING = 19,
  VAULT_STATUS_CONSENSUS_BRANCH_EXPIRY = 20,
  VAULT_STATUS_ONE_TIME_ADDRESS_VERIFICATION_DISABLED = 21,
  VAULT_STATUS_UNSUPPORTED_REQUEST = 22,
  VAULT_STATUS_UNSUPPORTED_VERSION = 23,
  VAULT_STATUS_BACKUP_MISMATCH = 24,
  VAULT_STATUS_BACKUP_EXHAUSTED = 25,
  VAULT_STATUS_ROUND_CONTINUATION_UNAVAILABLE = 26,
  VAULT_STATUS_EXTERNAL_SAPLING_RECIPIENT = 27,
  VAULT_STATUS_ORCHARD_INFLOW = 28,
  VAULT_STATUS_SAPLING_NEW_FUNDS = 29,
  VAULT_STATUS_MIXED_PURPOSE = 30,
  VAULT_STATUS_EXPIRY_OUT_OF_RANGE = 31,
  VAULT_STATUS_PQ_TRANSPARENT_NOT_OWNED = 33,
  VAULT_STATUS_MULTIPLE_EXTERNAL_RECIPIENTS = 34,
  VAULT_STATUS_RETIRED_REQUEST = 35,
};
/* END generated VaultNativeStatus */

/* Commands, facts, flags and limits. Rust owns every value. */
/* BEGIN generated constants */
#define VAULT_SESSION_STATE 8u
#define VAULT_SESSION_ADMISSION_BEGIN 9u
#define VAULT_SESSION_ADMISSION_END 10u
#define VAULT_SESSION_CLEANUP_FAILED 11u
#define VAULT_SESSION_LOCK_PENDING 1u
#define VAULT_SESSION_LOCK_IN_FLIGHT 2u
#define VAULT_SESSION_LOCK_FAILURE 4u
#define VAULT_SESSION_CLOSE_PENDING 8u
#define VAULT_SESSION_SWITCH_PENDING 16u
#define VAULT_SESSION_CLEANUP_FAULT 32u
#define VAULT_SNAPSHOT_LOCK_FAILED 1u
#define VAULT_SNAPSHOT_ADDITION 2u
#define VAULT_LIFECYCLE_ACTIVE 1u
#define VAULT_LIFECYCLE_INACTIVE 2u
#define VAULT_LIFECYCLE_BACKGROUND 3u
#define VAULT_LIFECYCLE_LOCK_NOW 4u
#define VAULT_LIFECYCLE_WAKE 5u
#define VAULT_LIFECYCLE_ADMISSION 6u
#define VAULT_LIFECYCLE_DRAIN 7u
#define VAULT_LIFECYCLE_USER_LOCK 8u
#define VAULT_LIFECYCLE_CLOSE_HIDDEN 9u
#define VAULT_LIFECYCLE_SETTLE 10u
#define VAULT_LIFECYCLE_DETACHED 11u
#define VAULT_LIFECYCLE_ROUND_CANCEL 12u
#define VAULT_LIFECYCLE_ROUND_END 13u
#define VAULT_LIFECYCLE_ROUND_HIDE 14u
#define VAULT_LIFECYCLE_ROUND_SETTLED 15u
#define VAULT_LIFECYCLE_SCAN_START 32u
#define VAULT_LIFECYCLE_CAMERA_CLOSED 33u
#define VAULT_LIFECYCLE_ADDRESS_VERIFY 34u
#define VAULT_LIFECYCLE_SCAN_CANCEL 35u
#define VAULT_LIFECYCLE_FLOW_END 36u
#define VAULT_LIFECYCLE_WORK_FAILED 37u
#define VAULT_LIFECYCLE_WORK_DONE 38u
#define VAULT_LIFECYCLE_HIDDEN 39u
#define VAULT_LIFECYCLE_EFFECTS_DONE 40u
#define VAULT_LIFECYCLE_PERMISSION_REQUEST 41u
#define VAULT_LIFECYCLE_PERMISSION_ARMED 42u
#define VAULT_LIFECYCLE_PERMISSION_GRANTED 43u
#define VAULT_LIFECYCLE_PERMISSION_DENIED 44u
#define VAULT_LIFECYCLE_PERMISSION_FAILED 45u
#define VAULT_LIFECYCLE_USER_LEAVE 46u
#define VAULT_LIFECYCLE_UNIFIED_SCAN_START 47u
#define VAULT_LIFECYCLE_UNIFIED_CAMERA_QUIET 48u
#define VAULT_LIFECYCLE_UNIFIED_CAMERA_CLOSED 49u
#define VAULT_LIFECYCLE_UNIFIED_SELECTED 50u
#define VAULT_LIFECYCLE_UNIFIED_WORK_FAILED 51u
#define VAULT_LIFECYCLE_UNIFIED_SELECTION_SEEN 52u
#define VAULT_LIFECYCLE_UNIFIED_CANCEL 53u
#define VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN 54u
#define VAULT_LIFECYCLE_UNIFIED_SELECTED_RETIRED 55u
#define VAULT_LIFECYCLE_UNIFIED_EFFECTS_DONE 56u
#define VAULT_LIFECYCLE_CAMERA_START 57u
#define VAULT_LIFECYCLE_CAMERA_OPENED 58u
#define VAULT_LIFECYCLE_CAMERA_STREAMING 59u
#define VAULT_LIFECYCLE_CAMERA_FENCED 60u
#define VAULT_LIFECYCLE_CAMERA_REBOUND 61u
#define VAULT_LIFECYCLE_CAMERA_RELEASED 62u
#define VAULT_LIFECYCLE_CAMERA_DISPOSED 63u
#define VAULT_LIFECYCLE_CAMERA_CAPTURE_CLOSED 64u
#define VAULT_LIFECYCLE_CAMERA_HIDDEN 65u
#define VAULT_LIFECYCLE_CAMERA_WORK_FAILED 66u
#define VAULT_LIFECYCLE_CAMERA_EFFECTS_DONE 67u
#define VAULT_LIFECYCLE_SETUP_FLOW_END 81u
#define VAULT_LIFECYCLE_SETUP_SUSPEND 82u
#define VAULT_LIFECYCLE_SETUP_RESUME 83u
#define VAULT_LIFECYCLE_EFFECT_COVER 1u
#define VAULT_LIFECYCLE_EFFECT_RETIRE 2u
#define VAULT_LIFECYCLE_EFFECT_END_OWNERS 4u
#define VAULT_LIFECYCLE_EFFECT_STOP 8u
#define VAULT_LIFECYCLE_EFFECT_RELEASE_CAMERA 16u
#define VAULT_LIFECYCLE_EFFECT_IDLE_RESET 32u
#define VAULT_LIFECYCLE_EFFECT_PUBLISH 64u
#define VAULT_LIFECYCLE_EFFECT_HOLD 128u
#define VAULT_LIFECYCLE_EFFECT_RELEASE 256u
#define VAULT_LIFECYCLE_EFFECT_RESUME 512u
#define VAULT_LIFECYCLE_EFFECT_REFRESH_COVER 1024u
#define VAULT_LIFECYCLE_EFFECT_KEEP_FRAME 2048u
#define VAULT_LIFECYCLE_EFFECT_LOCK_FAILED 4096u
#define VAULT_LIFECYCLE_EFFECT_EXPIRE_APPROVAL 8192u
#define VAULT_LIFECYCLE_EFFECT_CANCEL_APPROVAL 16384u
#define VAULT_LIFECYCLE_EFFECT_CLEANUP_DELAYED 32768u
#define VAULT_LIFECYCLE_EFFECT_CAMERA_REGISTER 65536u
#define VAULT_LIFECYCLE_EFFECT_CAMERA_CLOSE 131072u
#define VAULT_LIFECYCLE_EFFECT_ADDRESS_VERIFY 262144u
#define VAULT_LIFECYCLE_EFFECT_FLOW_COVER 524288u
#define VAULT_LIFECYCLE_EFFECT_FLOW_RETIRE 1048576u
#define VAULT_LIFECYCLE_EFFECT_FLOW_CHANGED 2097152u
#define VAULT_LIFECYCLE_EFFECT_PERMISSION_CHANGED 4194304u
#define VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE 8388608u
#define VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_CLOSE 16777216u
#define VAULT_LIFECYCLE_EFFECT_UNIFIED_COVER 33554432u
#define VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE 67108864u
#define VAULT_LIFECYCLE_EFFECT_UNIFIED_CHANGED 134217728u
#define VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_REGISTER 268435456u
#define VAULT_LIFECYCLE_EFFECT_CAMERA_CHANGED 536870912u
#define VAULT_LIFECYCLE_EFFECT_CREDENTIAL_CHANGED 1073741824u
#define VAULT_LIFECYCLE_EFFECT_SETUP_CHANGED 2147483648u
#define VAULT_CREDENTIAL_KIND_UNLOCK 1u
#define VAULT_CREDENTIAL_KIND_DELETE 2u
#define VAULT_CREDENTIAL_KIND_SETUP 3u
#define VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL 4u
#define VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL 5u
#define VAULT_CREDENTIAL_KIND_PHRASE_VIEW 6u
#define VAULT_CREDENTIAL_KIND_NETWORK_SWITCH 7u
#define VAULT_CREDENTIAL_PURPOSE_UNLOCK 1u
#define VAULT_CREDENTIAL_PURPOSE_CURRENT 2u
#define VAULT_CREDENTIAL_PURPOSE_SET 3u
#define VAULT_CREDENTIAL_PURPOSE_CONFIRM 4u
#define VAULT_CREDENTIAL_PURPOSE_DELETE 5u
#define VAULT_CREDENTIAL_PURPOSE_AUTHORIZE 6u
#define VAULT_CREDENTIAL_METHOD_PIN 1u
#define VAULT_CREDENTIAL_METHOD_PASSWORD 2u
#define VAULT_CREDENTIAL_FEEDBACK_NONE 0u
#define VAULT_CREDENTIAL_FEEDBACK_MISMATCH 1u
#define VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH 2u
#define VAULT_CREDENTIAL_FEEDBACK_DUPLICATE 3u
#define VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED 4u
#define VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE 5u
#define VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE 6u
#define VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE 7u
#define VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT 8u
#define VAULT_CREDENTIAL_FEEDBACK_DELAYED 9u
#define VAULT_CREDENTIAL_ACTION_PROMPT 1u
#define VAULT_CREDENTIAL_ACTION_ROOT_READ 2u
#define VAULT_CREDENTIAL_ACTION_POLICY_READ 4u
#define VAULT_CREDENTIAL_ACTION_PROBE 16u
#define VAULT_CREDENTIAL_ACTION_BIOMETRIC 64u
#define VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC 128u
#define VAULT_CREDENTIAL_ACTION_STEP 256u
#define VAULT_CREDENTIAL_ACTION_CANCEL 1024u
#define VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT 4096u
#define VAULT_CREDENTIAL_WORK_NONE 0u
#define VAULT_CREDENTIAL_WORK_ROOT_READ 1u
#define VAULT_CREDENTIAL_WORK_POLICY_READ 2u
#define VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE 5u
#define VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE 7u
#define VAULT_CREDENTIAL_WORK_RESULT_OK 0u
#define VAULT_CREDENTIAL_WORK_RESULT_FAILED 1u
#define VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE 2u
#define VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN 3u
#define VAULT_CREDENTIAL_WORK_RESULT_LOST 4u
#define VAULT_CREDENTIAL_WORK_RESULT_MISMATCH 5u
#define VAULT_CREDENTIAL_BIOMETRIC_SUCCESS 1u
#define VAULT_CREDENTIAL_BIOMETRIC_CANCELLED 2u
#define VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE 3u
#define VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT 4u
#define VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED 5u
#define VAULT_CREDENTIAL_BIOMETRIC_STORAGE 6u
#define VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED 7u
#define VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE 0u
#define VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING 1u
#define VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT 2u
#define VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE 3u
#define VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK 4u
#define VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE 5u
#define VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL 1u
#define VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS 2u
#define VAULT_CREDENTIAL_OUTCOME_NONE 0u
#define VAULT_CREDENTIAL_OUTCOME_COMPLETED 1u
#define VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED 2u
#define VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED 3u
#define VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED 4u
#define VAULT_CREDENTIAL_OUTCOME_CANCELLED 5u
#define VAULT_CREDENTIAL_OUTCOME_ABSENT 6u
#define VAULT_CREDENTIAL_OUTCOME_STORAGE 7u
#define VAULT_CREDENTIAL_OUTCOME_STALE 8u
#define VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION 9u
#define VAULT_CREDENTIAL_OUTCOME_BUSY 10u
#define VAULT_CREDENTIAL_OUTCOME_INACTIVE 11u
#define VAULT_CREDENTIAL_OUTCOME_EXPIRED 12u
#define VAULT_CREDENTIAL_OUTCOME_DENIED 13u
#define VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE 14u
#define VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED 15u
#define VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN 16u
#define VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST 17u
#define VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING 18u
#define VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT 19u
#define VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE 20u
#define VAULT_CREDENTIAL_OUTCOME_CONSUMED 21u
#define VAULT_CREDENTIAL_REASON_USER 1u
#define VAULT_CREDENTIAL_REASON_BACKGROUND 2u
#define VAULT_CREDENTIAL_REASON_LOCK 3u
#define VAULT_CREDENTIAL_REASON_EXPIRED 4u
#define VAULT_CREDENTIAL_REASON_SELECTION_REPLACED 5u
#define VAULT_CREDENTIAL_REASON_DETACHED 6u
#define VAULT_CREDENTIAL_REASON_CAPTURE 7u
#define VAULT_CREDENTIAL_PROMPT_DONE_BACK 1u
#define VAULT_CREDENTIAL_PROMPT_DONE_CANCEL 2u
#define VAULT_SETUP_MODE_CREATE 1u
#define VAULT_SETUP_MODE_RESTORE 2u
#define VAULT_SETUP_PHASE_CHOICE 1u
#define VAULT_SETUP_PHASE_CREDENTIAL 2u
#define VAULT_SETUP_PHASE_INTRODUCTION 3u
#define VAULT_SETUP_PHASE_WORDS_READY 4u
#define VAULT_SETUP_PHASE_QUIZ_READY 5u
#define VAULT_SETUP_PHASE_EXHAUSTED 6u
#define VAULT_SETUP_PHASE_CONFIRMED 7u
#define VAULT_SETUP_PHASE_SAVING 8u
#define VAULT_SETUP_PHASE_RESTORE_INPUT 9u
#define VAULT_SETUP_PHASE_COMPLETED 10u
#define VAULT_SETUP_PHASE_CANCELLED 11u
#define VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION 12u
#define VAULT_SETUP_PHASE_FAILED 13u
#define VAULT_SETUP_OUTCOME_NONE 0u
#define VAULT_SETUP_OUTCOME_COMPLETED 1u
#define VAULT_SETUP_OUTCOME_CANCELLED 2u
#define VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED 3u
#define VAULT_SETUP_OUTCOME_STORAGE 4u
#define VAULT_SETUP_OUTCOME_EXPIRED 5u
#define VAULT_SETUP_OUTCOME_INACTIVE 6u
#define VAULT_SETUP_OUTCOME_UNAVAILABLE 7u
#define VAULT_SETUP_OUTCOME_BUSY 8u
#define VAULT_SETUP_OUTCOME_STALE 9u
#define VAULT_SETUP_OUTCOME_INVALID_REQUEST 10u
#define VAULT_SETUP_OUTCOME_REWOUND 11u
#define VAULT_SETUP_OUTCOME_DENIED 12u
#define VAULT_SETUP_OUTCOME_INTERRUPTED 13u
#define VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN 14u
#define VAULT_SETUP_OUTCOME_INVALID_WORDS 15u
#define VAULT_SETUP_OUTCOME_ABSENT 16u
#define VAULT_SETUP_OUTCOME_CLOSED 17u
#define VAULT_SETUP_OUTCOME_SCREEN_CAPTURE 18u
#define VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE 19u
#define VAULT_SETUP_OUTCOME_CHOICE_CORRECT 20u
#define VAULT_SETUP_OUTCOME_CHOICE_WRONG 21u
#define VAULT_SETUP_REFUSAL_NONE 0u
#define VAULT_SETUP_REFUSAL_STORAGE 1u
#define VAULT_SETUP_REFUSAL_EXPIRED 2u
#define VAULT_SETUP_REFUSAL_INACTIVE 3u
#define VAULT_SETUP_REFUSAL_UNAVAILABLE 4u
#define VAULT_SETUP_REFUSAL_DENIED 5u
#define VAULT_SETUP_REFUSAL_SCREEN_CAPTURE 6u
#define VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE 7u
#define VAULT_SETUP_ACTION_PROMPT 1u
#define VAULT_SETUP_ACTION_WORK 2u
#define VAULT_SETUP_ACTION_SECRET_ERASE 4u
#define VAULT_SETUP_ACTION_RETIRE 32u
#define VAULT_SETUP_COMMAND_CHOOSE_METHOD 1u
#define VAULT_SETUP_COMMAND_REVEAL_WORDS 2u
#define VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN 3u
#define VAULT_SETUP_COMMAND_BEGIN_QUIZ 4u
#define VAULT_SETUP_COMMAND_SAVE 5u
#define VAULT_SETUP_COMMAND_RESUME_DISPLAY 6u
#define VAULT_SETUP_COMMAND_ADVANCE_WORDS 7u
#define VAULT_SETUP_COMMAND_CHOOSE_QUIZ 8u
#define VAULT_SETUP_COMMAND_BACK 9u
#define VAULT_SETUP_COMMAND_CANCEL 10u
#define VAULT_SETUP_COMMAND_INPUT_CANCEL 11u
#define VAULT_SETUP_COMMAND_ADVANCE_QUIZ 12u
#define VAULT_SETUP_WORK_NONE 0u
#define VAULT_SETUP_WORK_DRAFT_WORDS 1u
#define VAULT_SETUP_WORK_QUIZ_CHOICES 2u
#define VAULT_SETUP_WORK_SAVE_PREPARE 3u
#define VAULT_SETUP_WORK_SAVE_STAGE 4u
#define VAULT_SETUP_WORK_BIOMETRIC_BIND 5u
#define VAULT_SETUP_WORK_SAVE_COMMIT 6u
#define VAULT_SETUP_WORK_SAVE_ACK 7u
#define VAULT_SETUP_WORK_BIOMETRIC_RETIRE 8u
#define VAULT_SETUP_WORK_SAVE_RELEASE 9u
#define VAULT_SETUP_WORK_RELEASE_GRANT 10u
#define VAULT_SETUP_WORK_RESULT_OK 0u
#define VAULT_SETUP_WORK_RESULT_FAILED 1u
#define VAULT_SETUP_WORK_RESULT_STORAGE 2u
#define VAULT_SETUP_WORK_RESULT_UNCERTAIN 3u
#define VAULT_SETUP_WORK_RESULT_LOST 4u
#define VAULT_SETUP_WORK_RESULT_MISMATCH 5u
#define VAULT_SETUP_WORK_RESULT_SKIPPED 6u
#define VAULT_SETUP_WORK_RESULT_PENDING 7u
#define VAULT_SETUP_FLAG_SUSPENDED 1u
#define VAULT_SETUP_FLAG_QUIZ_PROTECTED 2u
#define VAULT_SETUP_FLAG_WORDS_RELEASED 4u
#define VAULT_SETUP_FLAG_INPUT_ACTIVE 8u
#define VAULT_SETUP_FLAG_BIOMETRICS 16u
#define VAULT_SETUP_FLAG_CREDENTIAL_ACCEPTED 32u
#define VAULT_SETUP_FLAG_CREDENTIAL_REWOUND 64u
#define VAULT_SETUP_FLAG_BORROW_OPEN 128u
#define VAULT_SETUP_FLAG_SAVE_COMMITTED 256u
#define VAULT_SETUP_FLAG_RETIRED 512u
#define VAULT_SETUP_FLAG_ADDITION_RENEWED 1024u
#define VAULT_SETUP_FLAG_ADDITION_LOCKED 2048u
#define VAULT_EXTRA_WORD_PHASE_INPUT 1u
#define VAULT_EXTRA_WORD_PHASE_PREPARING 2u
#define VAULT_EXTRA_WORD_PHASE_COMMITTING 3u
#define VAULT_EXTRA_WORD_PHASE_RETRY_CLEANUP 4u
#define VAULT_EXTRA_WORD_PHASE_CANCELLING 5u
#define VAULT_EXTRA_WORD_PHASE_CLOSING_CONTEXT 6u
#define VAULT_EXTRA_WORD_PHASE_OPENED 7u
#define VAULT_EXTRA_WORD_PHASE_CANCELLED 8u
#define VAULT_EXTRA_WORD_PHASE_CLOSED 9u
#define VAULT_EXTRA_WORD_PHASE_FAILED 10u
#define VAULT_EXTRA_WORD_ACTION_INPUT 1u
#define VAULT_EXTRA_WORD_ACTION_PREPARE 2u
#define VAULT_EXTRA_WORD_ACTION_COMMIT 4u
#define VAULT_EXTRA_WORD_ACTION_CANCEL 8u
#define VAULT_EXTRA_WORD_ACTION_CLOSE_CONTEXT 16u
#define VAULT_EXTRA_WORD_ACTION_RETIRE 32u
#define VAULT_EXTRA_WORD_FEEDBACK_NONE 0u
#define VAULT_EXTRA_WORD_FEEDBACK_MISMATCH 1u
#define VAULT_EXTRA_WORD_FEEDBACK_INVALID 2u
#define VAULT_EXTRA_WORD_FEEDBACK_LIMIT 3u
#define VAULT_EXTRA_WORD_OUTCOME_NONE 0u
#define VAULT_EXTRA_WORD_OUTCOME_OPENED 1u
#define VAULT_EXTRA_WORD_OUTCOME_CANCELLED 2u
#define VAULT_EXTRA_WORD_OUTCOME_CLOSED 3u
#define VAULT_EXTRA_WORD_OUTCOME_ABSENT 4u
#define VAULT_EXTRA_WORD_OUTCOME_BUSY 5u
#define VAULT_EXTRA_WORD_OUTCOME_INACTIVE 6u
#define VAULT_EXTRA_WORD_OUTCOME_EXPIRED 7u
#define VAULT_EXTRA_WORD_OUTCOME_DENIED 8u
#define VAULT_EXTRA_WORD_OUTCOME_UNAVAILABLE 9u
#define VAULT_EXTRA_WORD_OUTCOME_STORAGE 10u
#define VAULT_EXTRA_WORD_OUTCOME_CLEANUP_UNCERTAIN 11u
#define VAULT_EXTRA_WORD_OUTCOME_STALE 12u
#define VAULT_EXTRA_WORD_OUTCOME_INVALID_REQUEST 13u
#define VAULT_EXTRA_WORD_FLAG_CAPABILITY_READY 1u
#define VAULT_EXTRA_WORD_FLAG_CONTEXT_ACTIVE 2u
#define VAULT_EXTRA_WORD_FLAG_RETRYING 4u
#define VAULT_EXTRA_WORD_FLAG_CLOSING_AFTER_INPUT 8u
#define VAULT_EXTRA_WORD_FLAG_CLEANUP_UNCERTAIN 16u
#define VAULT_EXTRA_WORD_FLAG_RETIRED 32u
#define VAULT_ADDITION_PHASE_CAPACITY 1u
#define VAULT_ADDITION_PHASE_TRANSFERRING 2u
#define VAULT_ADDITION_PHASE_LOCKING 3u
#define VAULT_ADDITION_PHASE_LOCKED 4u
#define VAULT_ADDITION_PHASE_FULL 5u
#define VAULT_ADDITION_PHASE_CANCELLED 6u
#define VAULT_ADDITION_PHASE_FAILED 7u
#define VAULT_ADDITION_ACTION_CHECK_CAPACITY 1u
#define VAULT_ADDITION_ACTION_TRANSFER 2u
#define VAULT_ADDITION_ACTION_LOCK 4u
#define VAULT_ADDITION_ACTION_RETIRE 8u
#define VAULT_ADDITION_OUTCOME_NONE 0u
#define VAULT_ADDITION_OUTCOME_LOCKED 1u
#define VAULT_ADDITION_OUTCOME_FULL 2u
#define VAULT_ADDITION_OUTCOME_CANCELLED 3u
#define VAULT_ADDITION_OUTCOME_BUSY 4u
#define VAULT_ADDITION_OUTCOME_INACTIVE 5u
#define VAULT_ADDITION_OUTCOME_STALE 6u
#define VAULT_ADDITION_OUTCOME_STORAGE 7u
#define VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN 8u
#define VAULT_ADDITION_OUTCOME_ABSENT 9u
#define VAULT_ADDITION_OUTCOME_INVALID_REQUEST 10u
#define VAULT_ADDITION_FLAG_PAINTED 1u
#define VAULT_ADDITION_FLAG_CLEANUP_UNCERTAIN 2u
#define VAULT_ADDITION_FLAG_LOCK_OWED 4u
#define VAULT_ADDITION_FLAG_RETIRED 8u
#define VAULT_SETUP_FEEDBACK_NONE 0u
#define VAULT_SETUP_FEEDBACK_INVALID_WORDS 1u
#define VAULT_SETUP_FEEDBACK_BIOMETRIC_SKIPPED 2u
#define VAULT_SETUP_FEEDBACK_QUIZ_CORRECT 3u
#define VAULT_SETUP_FEEDBACK_QUIZ_WRONG 4u
#define VAULT_SETUP_METHOD_PIN 1u
#define VAULT_SETUP_METHOD_PASSWORD 2u
#define VAULT_SETUP_CAUSE_NONE 0u
#define VAULT_SETUP_CAUSE_CANCELLED 1u
#define VAULT_SETUP_CAUSE_INTERRUPTED 2u
#define VAULT_SETUP_CAUSE_UNAVAILABLE 3u
#define VAULT_SETUP_CAUSE_EXPIRED 4u
#define VAULT_SETUP_CAUSE_CAPTURE 5u
#define VAULT_SETUP_CAUSE_EXPOSURE 6u
#define VAULT_SETUP_BORROW_KIND_WORDS 1u
#define VAULT_SETUP_BORROW_KIND_QUIZ 2u
#define VAULT_SETUP_BORROW_KIND_PHRASE 3u
#define VAULT_FLOW_SCANNING 1u
#define VAULT_FLOW_STOPPING 2u
#define VAULT_FLOW_CANDIDATE 3u
#define VAULT_FLOW_PRESENTING 5u
#define VAULT_FLOW_CLOSING 6u
#define VAULT_FLOW_DRAINED 7u
#define VAULT_FLOW_CLOSED 8u
#define VAULT_UNIFIED_PHASE_NONE 0u
#define VAULT_UNIFIED_PHASE_SCANNING 1u
#define VAULT_UNIFIED_PHASE_STOPPING 2u
#define VAULT_UNIFIED_PHASE_CANDIDATE 3u
#define VAULT_UNIFIED_PHASE_TRANSFERRING 4u
#define VAULT_UNIFIED_PHASE_HANDOFF 5u
#define VAULT_UNIFIED_PHASE_PASSIVE 6u
#define VAULT_UNIFIED_PHASE_CLOSING 7u
#define VAULT_UNIFIED_PHASE_DRAINED 8u
#define VAULT_UNIFIED_PHASE_CLOSED 9u
#define VAULT_UNIFIED_KIND_NONE 0u
#define VAULT_UNIFIED_KIND_ADDRESS 1u
#define VAULT_UNIFIED_KIND_REQUEST 2u
#define VAULT_FLOW_CODE_NONE 0u
#define VAULT_FLOW_CODE_UNSUPPORTED_QR 1u
#define VAULT_FLOW_CODE_PAYMENT_LINK 2u
#define VAULT_FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK 6u
#define VAULT_FLOW_CODE_CANCELLED 9u
#define VAULT_FLOW_CODE_UNAVAILABLE 12u
#define VAULT_FLOW_CODE_STORAGE 14u
#define VAULT_FLOW_CODE_NATIVE 15u
#define VAULT_FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED 16u
#define VAULT_FLOW_FLAG_CONSUMED 1u
#define VAULT_FLOW_FLAG_MAILBOX_SCANNING 16u
#define VAULT_FLOW_FLAG_MAILBOX_READY 32u
#define VAULT_FLOW_FLAG_MAILBOX_ERROR 64u
#define VAULT_FLOW_FLAG_MAILBOX_REVOKED 128u
#define VAULT_FLOW_FLAG_MAILBOX_RETIRED 256u
#define VAULT_FLOW_CONSUME_CONSUMED 1u
#define VAULT_FLOW_CONSUME_CHANGED 2u
#define VAULT_FLOW_CONSUME_BUSY 3u
#define VAULT_FLOW_CONSUME_ABSENT 4u
#define VAULT_FLOW_REPORT_PROGRESS 1u
#define VAULT_FLOW_REPORT_READY 2u
#define VAULT_FLOW_REPORT_FAILURE 3u
#define VAULT_FLOW_REPORT_REVOKED 4u
#define VAULT_FLOW_REPORT_FLOW_FAILURE 6u
#define VAULT_LIFECYCLE_REPLY_LOCKED 1u
#define VAULT_LIFECYCLE_REPLY_BUSY 2u
#define VAULT_LIFECYCLE_REPLY_STORAGE 3u
#define VAULT_LIFECYCLE_REPLY_INTERRUPTED 4u
#define VAULT_LIFECYCLE_REPLY_CLOSED 5u
#define VAULT_LIFECYCLE_REPLY_NOT_OPEN 6u
#define VAULT_LIFECYCLE_REPLY_SETTLED 7u
#define VAULT_LIFECYCLE_REPLY_ROUND_CLOSED 8u
#define VAULT_LIFECYCLE_REPLY_ROUND_RETAINED 9u
#define VAULT_LIFECYCLE_REPLY_ROUND_ABSENT 10u
#define VAULT_LIFECYCLE_REPLY_ROUND_HIDDEN 11u
#define VAULT_LIFECYCLE_REPLY_ROUND_REVIEW 12u
#define VAULT_LIFECYCLE_REPLY_ROUND_RESPONSE 13u
#define VAULT_LIFECYCLE_REPLY_PERMISSION_GRANTED 14u
#define VAULT_LIFECYCLE_REPLY_PERMISSION_DENIED 15u
#define VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE 16u
#define VAULT_ROUND_PHASE_NONE 0u
#define VAULT_ROUND_PHASE_SCANNING 1u
#define VAULT_ROUND_PHASE_STOPPING 2u
#define VAULT_ROUND_PHASE_STOPPED 3u
#define VAULT_ROUND_PHASE_PREPARING 4u
#define VAULT_ROUND_PHASE_REVIEW 5u
#define VAULT_ROUND_PHASE_APPROVAL 6u
#define VAULT_ROUND_PHASE_RESPONSE 7u
#define VAULT_ROUND_PHASE_CLOSING 8u
#define VAULT_LIFECYCLE_FLAG_ADMITTED 1u
#define VAULT_LIFECYCLE_FLAG_DRAIN 2u
#define VAULT_LIFECYCLE_FLAG_USER_LEAVE_CONSUMED 4u
#define VAULT_LIFECYCLE_FLAG_SELECTED_MAILBOX 8u
#define VAULT_CAMERA_OS_NOT_DETERMINED 1u
#define VAULT_CAMERA_OS_DENIED 2u
#define VAULT_CAMERA_OS_RESTRICTED 3u
#define VAULT_CAMERA_OS_AUTHORIZED 4u
#define VAULT_PERMISSION_PHASE_NONE 0u
#define VAULT_PERMISSION_PHASE_ARM 1u
#define VAULT_PERMISSION_PHASE_PROMPT 2u
#define VAULT_PERMISSION_PHASE_COMPLETE 3u
#define VAULT_PERMISSION_PHASE_REVOKED 4u
#define VAULT_CAMERA_PHASE_NONE 0u
#define VAULT_CAMERA_PHASE_REGISTERED 1u
#define VAULT_CAMERA_PHASE_RESERVED 2u
#define VAULT_CAMERA_PHASE_STARTING 3u
#define VAULT_CAMERA_PHASE_OPENED 4u
#define VAULT_CAMERA_PHASE_STREAMING 5u
#define VAULT_CAMERA_PHASE_PAUSED 6u
#define VAULT_CAMERA_PHASE_FENCING 7u
#define VAULT_CAMERA_PHASE_FENCED 8u
#define VAULT_CAMERA_PHASE_HANDOFF 9u
#define VAULT_CAMERA_PHASE_ACTIVE 10u
#define VAULT_CAMERA_PHASE_CLOSING 11u
#define VAULT_CAMERA_PHASE_CLOSED 12u
#define VAULT_CAMERA_PHASE_RELEASING 13u
#define VAULT_CAMERA_PHASE_HANDOFF_FAULT 14u
#define VAULT_CAMERA_PHASE_CLEANUP_FAULT 15u
#define VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS 1u
#define VAULT_CAMERA_PURPOSE_UNIFIED 2u
#define VAULT_CAMERA_PURPOSE_REQUEST_REVIEW 3u
#define VAULT_CAMERA_ACTION_RUN 1u
#define VAULT_CAMERA_ACTION_PAUSE 2u
#define VAULT_CAMERA_ACTION_RESUME 4u
#define VAULT_CAMERA_ACTION_FENCE 8u
#define VAULT_CAMERA_ACTION_REBIND 16u
#define VAULT_CAMERA_ACTION_FIRST_FRAME 32u
#define VAULT_CAMERA_ACTION_TORCH 64u
#define VAULT_CAMERA_ACTION_RELEASE_HOST 128u
#define VAULT_CAMERA_FAULT_NONE 0u
#define VAULT_CAMERA_FAULT_HANDOFF 1u
#define VAULT_CAMERA_FAULT_CLEANUP 2u
#define VAULT_PRIVACY_BIND 1u
#define VAULT_PRIVACY_PROTECT 2u
#define VAULT_PRIVACY_OBSERVE 3u
#define VAULT_PRIVACY_SETTLE 4u
#define VAULT_PRIVACY_WORD_SETTLED 5u
#define VAULT_PRIVACY_RETRY 6u
#define VAULT_PRIVACY_READY 7u
#define VAULT_PRIVACY_REMOVED 8u
#define VAULT_PRIVACY_DETACH 9u
#define VAULT_PRIVACY_SNAPSHOT 10u
#define VAULT_PRIVACY_OS_SAFE 4u
#define VAULT_PRIVACY_SURFACES_SAFE 8u
#define VAULT_PRIVACY_WORD_BORROW 16u
#define VAULT_PRIVACY_NATIVE_FAULT 32u
#define VAULT_PRIVACY_FORCE 64u
#define VAULT_PRIVACY_SELECTION_RETIRED 128u
#define VAULT_PRIVACY_DID_REMOVE 256u
#define VAULT_PRIVACY_ATTACH 512u
#define VAULT_PRIVACY_FLAG_HELD 1u
#define VAULT_PRIVACY_FLAG_RELEASABLE 2u
#define VAULT_PRIVACY_FLAG_PUBLISH 4u
#define VAULT_PRIVACY_FLAG_INSTALL 8u
#define VAULT_PRIVACY_FLAG_ATTACHED 16u
#define VAULT_PRIVACY_FLAG_EXHAUSTED 32u
#define VAULT_PRIVACY_REPLY_SNAPSHOT 0u
#define VAULT_PRIVACY_REPLY_REMOVE 1u
#define VAULT_PRIVACY_REPLY_RELEASED 2u
#define VAULT_PRIVACY_REPLY_UNSAFE 3u
#define VAULT_PRIVACY_REPLY_STALE 4u
#define VAULT_PRIVACY_STATE_OPEN 1u
#define VAULT_PRIVACY_STATE_LOCKED 2u
#define VAULT_PRIVACY_STATE_EMPTY 3u
#define VAULT_PRIVACY_STATE_LOCK_UNCONFIRMED 4u
#define VAULT_PRIVACY_STATE_UNAVAILABLE 5u
#define VAULT_ADMIT_START 1u
#define VAULT_ADMIT_READ 2u
#define VAULT_ADMIT_CLOSE 3u
#define VAULT_ADMIT_RESUME 4u
#define VAULT_ADMIT_CAMERA 5u
#define VAULT_ADMIT_OWNED 6u
#define VAULT_FACT_FOREGROUND 1u
#define VAULT_FACT_CLEANUP_FAULT 2u
#define VAULT_FACT_ROOT 4u
#define VAULT_FACT_OPERATION 8u
#define VAULT_FACT_CAMERA_OWNER 16u
#define VAULT_FACT_PRESENTATION 32u
#define VAULT_FACT_ROOT_REGISTERED 64u
#define VAULT_FACT_EXCLUSIVE 128u
#define VAULT_FACT_UNREGISTERED 256u
#define VAULT_FACT_UNCOVERED 512u
#define VAULT_FACT_DEVICE_SAFE 1024u
#define VAULT_FACT_STALE 2048u
#define VAULT_FACT_CAMERA_RETAINED 8192u
#define VAULT_FACT_ADDRESS_ONLY 16384u
#define VAULT_FACT_DELIBERATE 32768u
#define VAULT_FACT_CAPTURE_CLOSED 65536u
#define VAULT_ADMISSION_OK 0u
#define VAULT_ADMISSION_STORAGE 1u
#define VAULT_ADMISSION_INACTIVE 2u
#define VAULT_ADMISSION_BUSY 3u
#define VAULT_STORAGE_AREA_VAULT 1u
#define VAULT_STORAGE_AREA_SECURITY_LOG 2u
#define VAULT_STORAGE_AREA_POLICY 3u
#define VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION 1u
#define VAULT_POLICY_SETTING_AUTO_LOCK 2u
#define VAULT_POLICY_OP_BOOTSTRAP 1u
#define VAULT_POLICY_OP_READ 2u
#define VAULT_POLICY_OP_SET 3u
#define VAULT_POLICY_OP_READ_CACHED 4u
#define VAULT_SECURITY_EVENT_BEGIN 1u
#define VAULT_SECURITY_EVENT_END 2u
#define VAULT_SECURITY_EVENT_CANCEL 3u
#define VAULT_SECURITY_EVENT_RECORD 4u
#define VAULT_SECURITY_EVENT_FLUSH_PENDING 5u
#define VAULT_SECURITY_SOURCE_SETUP_CREATED 1u
#define VAULT_SECURITY_SOURCE_SETUP_RESTORED 2u
#define VAULT_SECURITY_SOURCE_ROUND_RESPONSE 3u
#define VAULT_SECURITY_SOURCE_PASSCODE_CHANGED 4u
#define VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED 5u
#define VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED 6u
#define VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED 7u
#define VAULT_SECURITY_SOURCE_NETWORK 8u
#define VAULT_SECURITY_SOURCE_IGNORED 9u
#define VAULT_SECURITY_FLAG_LOG_FLUSH 16u
#define VAULT_QR_ACCOUNT 1u
#define VAULT_QR_RESPONSE 2u
#define VAULT_QR_BOOST 4u
#define VAULT_QR_HELD 8u
#define VAULT_QR_SHOW 1u
#define VAULT_QR_BRIGHT 2u
#define VAULT_RETAIN_CLOSING 1u
#define VAULT_RETAIN_ROOT_LOST 2u
#define VAULT_WORK_ADDRESS_SCAN 1u
#define VAULT_WORK_SECRET_REVEAL 2u
#define VAULT_WORK_SIGNING_ROUND 3u
#define VAULT_WORK_UNIFIED_SCAN 4u
#define VAULT_WORK_CREDENTIAL 5u
#define VAULT_WORK_SETUP 6u
#define VAULT_WORK_PHASE_PRIVATE 1u
#define VAULT_WORK_PHASE_RETAINED 2u
#define VAULT_WORK_PHASE_SIGNING_DISPLAY 3u
#define VAULT_WORK_RETIRE_INACTIVE 1u
#define VAULT_WORK_RETIRE_BACKGROUND 2u
#define VAULT_WORK_RETIRE_LOCK 3u
#define VAULT_QUIZ_RETRY 2u
#define VAULT_QUIZ_EXHAUSTED 3u
#define VAULT_QUIZ_COMPLETE 4u
#define VAULT_LIMIT_PROTECTED_ACTION_MS 120000u
#define VAULT_LIMIT_CAMERA_START_MS 10000u
#define VAULT_LIMIT_SETUP_DRAFT_MS 300000u
#define VAULT_LIMIT_WALLET_DOCUMENT_BYTES 1652u
#define VAULT_LIMIT_WALLET_COUNTER_BYTES 128u
#define VAULT_LIMIT_WALLET_ROOT_RECORD_BYTES 103u
#define VAULT_LIMIT_VAULT_PAYLOAD_BYTES 80u
#define VAULT_LIMIT_SECURITY_LOG_BYTES 211u
#define VAULT_LIMIT_SECURITY_LOG_MAX_DAY 2932896u
#define VAULT_LIMIT_SECURITY_LOG_MAX_COUNT 255u
#define VAULT_LIMIT_VAULT_NAME_BYTES 128u
#define VAULT_LIMIT_AVATARS 15u
#define VAULT_LIMIT_PIN_DIGITS 6u
#define VAULT_LIMIT_PASSWORD_MIN_BYTES 8u
#define VAULT_LIMIT_PASSWORD_MAX_BYTES 64u
#define VAULT_LIMIT_PASSPHRASE_BYTES 256u
#define VAULT_LIMIT_UR_FRAGMENT_BYTES 4096u
#define VAULT_WALLET_COMMAND_COMMIT 33u
#define VAULT_WALLET_COMMAND_OBSERVE 34u
#define VAULT_WALLET_COMMAND_ROOT_RECORD 35u
#define VAULT_WALLET_COMMAND_READ_ROOT_RECORD 36u
#define VAULT_WALLET_ORPHAN_ABSENT 0u
#define VAULT_WALLET_ORPHAN_PREPARE_ONLY 1u
#define VAULT_WALLET_ORPHAN_ROOT_ONLY 2u
#define VAULT_WALLET_ORPHAN_DOCUMENT_ONLY 3u
#define VAULT_WALLET_ORPHAN_BOTH 4u
#define VAULT_WALLET_ORPHAN_CUSTODY_MISSING 5u
#define VAULT_WALLET_ORPHAN_INTERRUPTED_SETUP 6u
#define VAULT_WALLET_ORPHAN_CORRUPT 7u
#define VAULT_WALLET_ORPHAN_UNAVAILABLE 8u
#define VAULT_WALLET_ORPHAN_UNCERTAIN 9u
#define VAULT_WALLET_OBSERVE_ROOT_RECORD 1u
#define VAULT_WALLET_OBSERVE_DOCUMENT 2u
#define VAULT_WALLET_OBSERVE_COUNTER 4u
#define VAULT_WALLET_OBSERVE_JOURNAL_PENDING 8u
#define VAULT_WALLET_OBSERVE_JOURNAL_FINISHED 16u
#define VAULT_WALLET_OBSERVE_UNCERTAIN 32u
#define VAULT_WALLET_SETTLEMENT_UNCHANGED 0u
#define VAULT_WALLET_SETTLEMENT_COMMITTED_CHANGED 1u
#define VAULT_WALLET_SETTLEMENT_UNCERTAIN 2u
#define VAULT_WALLET_SETTLEMENT_UNKNOWN_HANDLE 3u
#define VAULT_WALLET_ROOT_FACT_ABSENT 0u
#define VAULT_WALLET_ROOT_FACT_KEYCHAIN 1u
#define VAULT_WALLET_ROOT_FACT_WRAPPED_KEY 2u
/* END generated constants */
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
typedef struct VaultNetworkAuthorizationResult {
  uint32_t status;
  VaultNativeToken token;
} VaultNetworkAuthorizationResult;
VaultNetworkStateResult vault_network_state(void);
/* Native platform only, after confirmed empty custody and complete cleanup. */
uint32_t vault_network_wallet_removed(void);
uint32_t vault_network_bind_current(const uint8_t *generation, size_t len);
VaultNetworkAuthorizationResult vault_network_authorization_begin(
    const uint8_t *generation, size_t len);
VaultNetworkSwitchResult vault_network_switch_begin(
    uint32_t target, const uint8_t *generation, size_t len,
    const uint8_t *authorization, size_t authorization_len);
uint32_t vault_network_switch_prepare(
    VaultNativeToken token, const uint8_t *payload, size_t len);
uint32_t vault_network_switch_commit(VaultNativeToken token);
uint32_t vault_network_switch_cancel(VaultNativeToken token);
/* Status: 0 ok, 1 invalid input, 2 invalid handle, 3 binding mismatch,
 * 4 pending, 5 expired, 6 invalid lease, 7 unavailable, 8 operation failed,
 * 9 internal, 10 response limit, 11 selected transaction network mismatch,
 * 13 scan/preflight resource limit (the matched scan owner is discarded),
 * 14 process viewing identity unavailable, 15 stale viewing generation/install,
 * 16 passphrase entries differ after standard NFKD normalization,
 * 19 unsupported Sapling spend or output (the matched scan owner is discarded),
 * 20 NU7 expiry precedes network activation (no signing authority is granted),
 * 21 local one-time input verification is disabled,
 * 22 unsupported typed request, 23 unsupported typed message version,
 * 24 backup mismatch (same draft pending), 25 backup exhausted (exact draft erased),
 * 26 continuation requires a signing owner that this phone already closed,
 * 27 A positive Sapling output pays an external Sapling recipient.
 * 28 Verified Orchard outputs exceed verified Orchard inputs.
 * 29 Sapling outputs add new Sapling funds or lack positive owned Sapling input.
 * 11 describes request/selection mismatch, never corrupt custody.
 * Failure outputs are empty/zero. */
typedef struct VaultNativeLeaseResult {
  uint32_t status;
  VaultNativeToken lease;
} VaultNativeLeaseResult;

/* Native storage areas. Rust owns all path operations, owner/link/mode/size
 * checks, temporary publication and sync under the installed directory.
 * area: 1 vault-root-v1, 2 security-log, 3 settings policy.
 * The protection callbacks are iOS-only; Android passes NULL and Rust enforces
 * permissions directly under no-backup storage. apply runs before the first
 * byte of a new temporary and when a directory is first created; verify runs
 * on every read and on the target immediately after rename. Callback result 0
 * is success, 2 is a confirmed protection mismatch, and any other nonzero
 * answer is an unavailable/unread check (not a confirmed mismatch). Callbacks
 * never re-enter Rust, receive no secret and run on the existing worker, never
 * the main thread. A missing iOS callback or nonzero answer is a storage
 * failure. Install each area once per process on the worker; retry unavailable. */
typedef struct VaultStorageProtection {
  void *context;
  uint32_t (*apply)(void *context, const char *path, uint32_t directory);
  uint32_t (*verify)(void *context, const char *path, uint32_t directory);
} VaultStorageProtection;
uint32_t vault_storage_install(uint32_t area, const uint8_t *path, size_t len,
    const VaultStorageProtection *protection);

/* Settings policy owned by Rust, storing versioned records under the policy
 * area: setting 1 is one-time address verification (0/1), setting 2 is the
 * Auto-lock delay (0/30/60 seconds). op 1 bootstraps, 2 reads, 3 sets, 4 reads
 * only the in-memory cached value without file I/O (unavailable when not
 * loaded or failed). facts carries native admission facts; one-time SET
 * checks START admission before publishing OFF and Auto-lock SET requires
 * FOREGROUND. One-time SET publishes OFF before the pending marker and value,
 * then ON, then removes the marker; a busy refusal leaves policy, files and
 * tickets unchanged, and a failed change republishes OFF and latches
 * unavailable. Auto-lock SET writes atomically and reads back before the
 * Auto-lock owner uses it; an unreadable preference is an immediate lock
 * (0 seconds). On a changed SET in an eligible open base or extra-word vault
 * it also queues ActivityKind::Settings with local_day and sets
 * VAULT_SECURITY_FLAG_LOG_FLUSH in flags. Invalid local_day skips logging
 * without blocking or failing the setting write. */
typedef struct VaultPolicyResult {
  uint32_t status;
  uint32_t value;
  uint32_t flags; /* VAULT_SECURITY_FLAG_LOG_FLUSH */
} VaultPolicyResult;
VaultPolicyResult vault_policy_setting_logged(uint32_t setting, uint32_t op,
    uint32_t value, uint32_t facts, uint32_t local_day);

/* Process registry of admitted private work and its sticky cleanup-fault
 * latch. Kind 1 is receive-address verification. Begin returns a nonzero
 * ticket below 2^63, or 0 while any fault is latched, for an unknown kind or
 * when full. End with an unknown ticket and fault with an unknown kind latch
 * an unattributed fault. Faults and pending are bit masks of 1 << kind (fault
 * bit 0 unattributed); a nonzero fault mask refuses private work and no entry
 * point clears it. */
uint64_t vault_work_begin(uint32_t kind);
uint32_t vault_work_phase(uint64_t ticket, uint32_t phase);
uint32_t vault_work_retirement(uint64_t ticket);
uint32_t vault_work_end(uint64_t ticket);
uint32_t vault_work_fault(uint32_t kind);
uint32_t vault_work_faults(void);
uint32_t vault_work_pending(void);

/* The one admission decision for protected work. Native reports the facts only
 * it can see; Rust adds its session, Auto-lock and registered work. The order is
 * storage, inactive, busy. VAULT_FACT_STALE marks an interrupted read, which is
 * inactive. Unknown input reads as storage. */
uint32_t vault_admission(uint32_t purpose, uint32_t facts);

/* One while the registered round or scan may keep its display and continue.
 * Native names the exact work and reports only its own cleanup and root. */
uint32_t vault_work_retained(uint64_t ticket, uint32_t facts);

/* Whether an id may hold the one QR display and raise brightness. Native names
 * what the id is now with VAULT_QR_ACCOUNT, RESPONSE, BOOST and HELD, and keeps
 * only the lease and the brightness to restore. Answers VAULT_QR_SHOW and
 * VAULT_QR_BRIGHT bits; zero shows nothing. */
uint32_t vault_qr_display(uint32_t facts);

/* Session state, the short admission permit and the cleanup-fault report. Lock
 * and hidden close belong to vault_lifecycle_event. ADMISSION_BEGIN grants an
 * exact nonzero process-local id that ADMISSION_END takes; it is never a display
 * or custody authorization. Control metadata remains available on errors; it is
 * not a private payload. CLEANUP_FAILED accepts zero for an unattributed
 * failure, and that failure is sticky. */
typedef struct VaultSessionTransitionResult {
  uint32_t status;
  uint32_t flags;
  uint64_t ticket;
  uint64_t revision;
  uint64_t generation;
  uint64_t wallet_epoch;
} VaultSessionTransitionResult;
VaultSessionTransitionResult vault_session_transition(uint32_t event, uint64_t ticket);

/* Value-free presentation, not custody admission. Selection locked1/open2/
 * switching3/locking4, hidden none0/opening1/open2/closing3, fault none0/storage1,
 * context kind unavailable0/base1/passphrase2. Flags lock-failed1/addition2.
 * native_fault is a reported cleanup failure (0/1), latched in the owner.
 * Revision is positive int64 and advances when the published facts change. */
typedef struct VaultSessionSnapshotResult {
  uint32_t status;
  uint32_t selection;
  uint32_t hidden;
  uint32_t fault;
  uint64_t revision;
  uint64_t generation;
  uint32_t kind;
  uint32_t flags;
} VaultSessionSnapshotResult;
VaultSessionSnapshotResult vault_session_snapshot(uint32_t native_fault);

/* One bounded metadata-only context check: stage1 admission/stage2 success.
 * The <=1024-byte JSON contains method, optional contextKind/contextGeneration/id
 * and optional reply {version,id,ownerId,phase,outcome}; never whole payloads.
 * Rust alone classifies methods and binds the current value-producing owner.
 * required0 means no context applies; otherwise kind/generation are the exact
 * checked echo. This observation grants no custody authority. */
typedef struct VaultWalletContextCheckResult {
  uint32_t status;
  uint32_t required;
  uint32_t kind;
  uint32_t reserved;
  uint64_t generation;
} VaultWalletContextCheckResult;
VaultWalletContextCheckResult vault_wallet_context_check(uint32_t stage,
    const uint8_t *metadata, size_t length);

/* Window proof only: release never grants custody admission.
 * Events: bind1, protect2, observe3, settle4, word-settled5, retry6,
 * ready7, removed8, detach9, snapshot10.
 * Facts: inventory bits0..1 (deferred0/empty1/occupied2/unavailable3),
 * OS-safe4, surfaces-safe8, word-borrow16, native-fault32,
 * force64, selection-retired128, did-remove256, attach512.
 * Reply: snapshot0, remove1, released2, unsafe3, stale4.
 * States: open1, locked2, empty3, lock-unconfirmed4, unavailable5.
 * Flags: held1, releasable2, publish4, install8, attached16, exhausted32.
 * Ready/removed echo the exact positive tuple; other events pass zeros.
 * Only bind uses owner0; all later calls echo that native window's owner.
 */
typedef struct VaultPrivacyCoverResult {
  uint32_t status;
  uint32_t reply;
  uint64_t owner;
  uint64_t cover_epoch;
  uint64_t selection_epoch;
  uint32_t state;
  uint32_t flags;
} VaultPrivacyCoverResult;
VaultPrivacyCoverResult vault_privacy_transition(uint32_t event, uint64_t owner,
    uint32_t facts, uint64_t cover_epoch, uint64_t selection_epoch, uint32_t state);



typedef struct VaultNativeFinishResult {
  uint32_t status;
  VaultMobileBuffer response;
} VaultNativeFinishResult;

/* Direct-native multi-wallet custody only. Eight u32-BE-length-prefixed fields:
 * every command's documented fields, all others empty. No field/result may enter
 * Flutter/JSON/logs. Return packet: outcome u32 BE, wait u64 BE, token[32], then
 * counter/document/extra as u32-BE-length fields.
 * Commands: 0 root (mandatory root fact field 7 byte; refuses existing root),
 * 1 empty (retry rereads a rooted no-document setup after a post-rename latch,
 * validates journal/store id and any wrapped root, then continues without
 * deleting a root),2 reserve,3 probe,4 durable ACK,5 fresh read,6 lock,7 hint,
 * 8 validate root/document,9 reserved (production rejects it),10 cancel exact authority,
 * 11 selected presentation cache,12 fresh-root presentation write,13 selection binding,
 * 14 stage draft addition (consume original draft only after exact durable ACK),
 * 15 selected session epoch,16 capacity,17 transfer setup authority,18 claim setup,
 * 19 reserved (rejected),20 onboarding reminder,21 selected summary,
 * 22 selected credential identity,33 commit staged owner,34 observe custody files
 * with root fact field 7 byte,35 write 103-byte root record field 0 with store id field 7,
 * 36 read the validated 103-byte wrapped root record into extra.
 * Commands 2,3,4,5,7,10,12,14,16,26 and 33 carry no document or counter field
 * (zero-based fields 1 and 2 must be empty): Rust reads the wallet files under the installed
 * vault area. Non-empty document/counter fields answer invalid input. Reserve persists
 * and reads back the counter under GATE before returning a token. Probe fields:
 * root,empty,empty,credential,material,clock,token,empty. Commit writes the counter,
 * rechecks its lock and selection fences, writes the changed document, and keeps
 * the durable receipt for ACK. Commit and cancel extra is one explicit settlement
 * byte: 0 unchanged, 1 committed-changed, 2 uncertain, 3 unknown handle. A cancel
 * of an unknown handle answers unknown (never proof of unchanged), while the last
 * retired handle remembers its real result. Cancel takes only token field 6 and
 * answers ok with that result byte; pending drains answer pending. A commit
 * reply without an extra result byte means uncertain.
 * Command 8 takes root field 0 and clock field 5, fields 1/2 empty; it validates
 * the stored document and counter in one storage hold, refuses/pends while an entry
 * is busy or staged, skips counter discard and latch clear when no document exists,
 * and clears uncertainty only after authenticated validation.
 * Outcome: 0 ok,1 mismatch,2 unavailable credential,3 full,4 delay,5 storage,6 stale,
 * 7 pending (never user success),8 invalid input. Free with vault_mobile_free.
 * Command 34 root fact field 7: 0 absent,1 opaque Keychain root present,
 * 2 wrapped Keystore alias present (requires root.bin). Extra is two bytes:
 * state then flags. States: 0 absent,1 prepare-only,2 root-only,3 document-only,
 * 4 both,5 custody-missing,6 interrupted-setup,7 corrupt,8 unavailable,
 * 9 uncertain. Flags bits: 1 root.bin present,2 document present,4 counter present,
 * 8 journal pending,16 journal finished,32 uncertainty latch. Command 36 takes
 * no fields and returns only a validated wrapped root record; absent or invalid
 * answers storage. Kind: 1 unlock,3 old credential,4 new credential,5 selected-wallet delete,
 * 6 check new credential.
 * Kind [6,1] uses the same charged check before recovery starts. The exact
 * native setup owner holds the checked slot key until command 14, cancel or
 * Lock. Command 14 begins a fresh bounded staging deadline.
 * Command 14: root,empty,empty,answers6-or-empty,draft-token32,empty,
 * checked-addition-token32,origin(1 created or 2 restored)+YYYY-MM[7] (exactly 8 bytes).
 * Rust reads the document and counter from installed vault files.
 * Creation uses14, not a consuming material export before durable write.
 * Command 11 extra: slot plaintext bytes 32..173 (141 bytes, no entropy),
 * followed by the selected session epoch (8-byte little-endian; total 149).
 * Command 12 field 6 must equal the editor-captured selected session epoch.
 * Command 15: selected session epoch only (8-byte little-endian); no input fields.
 * Successful command 3 Open/old credential/delete/reauthorize and command 14
 * setup staging return extra = method byte (1 PIN,2 password) + wallet id[16].
 * This identity is provisional until command 4 ACK and grants no access by itself.
 * Command 22 takes no fields and returns that 17-byte identity for the base selected
 * vault, including while a hidden passphrase context is active. Mutation fences apply.
 * These process-local epochs are not wallet IDs and do not survive Lock/reopen.
 * Command 27 fields 6/7: selected session/generation, each little-endian u64.
 * Its extra is short ID ASCII[9] + avatar byte (1..15) + display name UTF8[1..128].
 * The name belongs to the exact live viewing context. Hidden/base-empty names
 * are native device-private personas; no key, fingerprint or origin is returned.
 * It is display only and must not be written into stored/retained presentation.
 * Command 12 fields: root,empty,empty,empty,name UTF8,clock,session8,avatar byte.
 * Rust reads the document and counter from the installed vault files. Its clock is
 * required only for conservative recovery of an absent auxiliary counter.
 * Command 13 extra: store id[16] + selected wallet id[16], never other slots.
 * Native owner passes no document or counter bytes; Rust owns the installed
 * vault files, readback and fences. Commit and reserve hold GATE across their
 * storage-leaf work (GATE -> storage leaf order; only protection callbacks inside,
 * no re-entry or thread hop). Command 0 requires root fact field 7 byte; command
 * 7 answers storage without a document, so observe with command 34 first.
 * Command 35 validates the 103-byte envelope before writing; when the latch is
 * set, an exact-envelope retry rereads root.bin and the journal and finishes or
 * reports storage while keeping the root and latch on any mismatch. */
VaultNativeFinishResult vault_wallet_call(uint32_t command, const uint8_t *input, size_t len);

/* Exact originating request handle, never an authentication lease. */
uint32_t vault_native_cancel_handle(VaultNativeToken handle);

typedef struct VaultNativeDisplayResult {
  uint32_t status;
  VaultMobileBuffer display;
} VaultNativeDisplayResult;

/* Closed native signing-round intake. Admission creates the scan capability in
 * Rust with explicit native policy and limits; this ABI exposes no defaults. */
typedef struct VaultRoundScanResult {
  uint32_t status;
  VaultNativeToken scan;
  uint32_t unique_fragments;
  uint32_t expected_fragments;
  uint32_t frame_state; /* 0 ordinary begin, 1 incomplete, 2 duplicate, 3 request ready, 4 final replay-or-replacement begin */
} VaultRoundScanResult;

typedef struct VaultRoundScanStatusResult {
  uint32_t status;
  uint32_t phase; /* 1 collecting, 2 receiving, 3 camera stop, 4 hidden ack, 5 preparing */
  uint32_t unique_fragments;
  uint32_t expected_fragments;
} VaultRoundScanStatusResult;

typedef struct VaultRoundHiddenResult {
  uint32_t status;
  VaultNativeToken hidden;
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
} VaultRoundHiddenAcknowledgeResult;

typedef struct VaultRoundReviewResult {
  uint32_t status;
  VaultNativeToken review;
  uint8_t review_binding[32];
  VaultMobileBuffer review_json;
} VaultRoundReviewResult;

/* Intermediate handoff API: consumers switch together before release.
 * Prepared tokens reserve aliases only. Keep the previous owner's terminal
 * token until commit; use abort_prepared for candidate rollback. */
typedef struct VaultRoundPreparedResult {
  uint32_t status;
  uint32_t outcome; /* 1 prepared, 2 replay, 3 prepared replacement */
  VaultNativeToken candidate;
  VaultNativeToken request_retire;
  VaultNativeToken terminal_cancel;
  uint8_t review_binding[32];
  uint32_t review_bytes;
  VaultRoundResponseHandle response;
} VaultRoundPreparedResult;

typedef struct VaultRoundCommitResult {
  uint32_t status;
  uint32_t state; /* 1 prepared, 2 committed, 3 aborted, 4 aborted with predecessor retained */
  VaultNativeToken review; /* nonzero only for state 2 */
  VaultNativeToken request_retire;
  VaultNativeToken terminal_cancel;
} VaultRoundCommitResult;

typedef struct VaultRoundAbortResult {
  uint32_t status;
  uint32_t retained; /* authoritative only on success */
} VaultRoundAbortResult;

VaultRoundPreparedResult vault_round_prepare_hidden(VaultNativeToken hidden);
/* review names the candidate in this read-only result; it is not approval authority. */
VaultRoundReviewResult vault_round_prepared_review(VaultNativeToken candidate);
VaultRoundCommitResult vault_round_commit_prepared(VaultNativeToken candidate,
    const uint8_t *observed_binding, size_t observed_len);
VaultRoundCommitResult vault_round_prepared_state(VaultNativeToken candidate);
VaultRoundAbortResult vault_round_abort_prepared(VaultNativeToken candidate);

typedef struct VaultRoundLeaseResult {
  uint32_t status;
  VaultNativeToken lease;
} VaultRoundLeaseResult;

typedef struct VaultRoundResponseResult {
  uint32_t status;
  VaultRoundResponseHandle response;
} VaultRoundResponseResult;

typedef struct VaultRoundDisplayResult {
  uint32_t status;
  VaultMobileBuffer metadata_json;
} VaultRoundDisplayResult;

typedef struct VaultRoundFrameResult {
  uint32_t status;
  VaultMobileBuffer modules; /* mutable ASCII bytes, each 0x30 or 0x31 */
  uint32_t index;
  uint32_t frame_count;
  uint32_t side;
} VaultRoundFrameResult;

typedef struct VaultRoundDeliveryResult {
  uint32_t status;
  uint32_t delivery_state; /* 4 lost */
} VaultRoundDeliveryResult;

/* VAULT_ROUND_PHASE_* of the one round. Closing, cancelling, rollback and their
 * waits belong to the VAULT_LIFECYCLE_ROUND_* events. */
uint32_t vault_round_phase(void);
VaultRoundScanResult vault_custody_round_scan_begin(void);
VaultRoundScanResult vault_round_scan_frame(VaultNativeToken scan,
    const uint8_t *fragment, size_t len);
VaultRoundScanStatusResult vault_round_scan_status(VaultNativeToken scan);
VaultRoundHiddenResult vault_round_camera_stopped(VaultNativeToken scan);
VaultRoundHiddenAcknowledgeResult vault_round_acknowledge_hidden(VaultNativeToken hidden);
uint32_t vault_round_cancel_intake(VaultNativeToken scan);
VaultRoundReviewResult vault_custody_round_review(VaultNativeToken review);
/* now_ms is the sleep-inclusive clock vault_lifecycle_event reads, sampled at
 * each call. approve opens one window; finish and the first redisplay refuse
 * past it, and an unused lease may still roll back. */
VaultRoundLeaseResult vault_round_approve(VaultNativeToken review,
                                        const uint8_t *observed_binding,
                                        size_t observed_len, uint64_t now_ms);
uint32_t vault_round_rollback(VaultNativeToken lease);
VaultRoundResponseResult vault_custody_round_finish(VaultNativeToken lease,
                                                const uint8_t *protected_record,
                                                size_t len, uint64_t now_ms);
VaultRoundDisplayResult vault_round_redisplay(VaultRoundResponseHandle response,
                                              uint64_t now_ms);
VaultRoundFrameResult vault_round_response_frame(VaultRoundResponseHandle response,
                                                uint32_t index);
VaultRoundDeliveryResult vault_round_mark_delivery_lost(VaultRoundResponseHandle response);
uint32_t vault_round_conceal_request(VaultNativeToken request_retire);
uint32_t vault_round_terminal_cancel(VaultNativeToken terminal_cancel);

/* Exact transfer of the candidate Rust classified for one unified-scan work
 * ticket into address verification or round-zero request intake. Round
 * adoption returns a fresh selected token and returns post-replay frame_state
 * 1, 2 or 3; it does not acknowledge camera stop or hidden presentation.
 * Address adoption returns a status and starts an address check on the same
 * live ticket. Native passes no candidate bytes. */
uint32_t vault_unified_scan_adopt_address(uint64_t ticket);
VaultRoundScanResult vault_unified_scan_adopt_round(uint64_t ticket);

/* Native recovery UI only. Creation, restoration and backup editing are
 * untimed while pending; reset/background clears the exact draft.
 * Final Protect/restore admission starts an authoritative platform action
 * ticket capped at 300 seconds and a separate subordinate Rust confirming
 * clock capped at 300 seconds. Words never cross a Flutter channel. */
VaultNativeFinishResult vault_custody_dictionary(void); /* 2048 public words + LF */
VaultNativeLeaseResult vault_custody_create(void);
/* Exactly 24 big-endian u16 English word indices: 48 borrowed secret bytes. */
VaultNativeLeaseResult vault_custody_restore(const uint8_t *input, size_t len);
/* Completes only the exact checksum-validated restore draft. Success returns
 * the same 80-byte SECRET plaintext as backup confirmation. */
VaultNativeFinishResult vault_custody_complete_restore(VaultNativeToken token);
VaultNativeFinishResult vault_custody_words(VaultNativeToken token); /* 48 secret bytes */
/* One-use completion for the exact generated draft with completed quiz proof.
 * On success protect and clear the 80-byte secret payload. */
VaultNativeFinishResult vault_custody_complete_creation(VaultNativeToken token);
/* 22 bytes: version, outcome, word index, attempts, generation BE64, five BE16 word indices.
 * Clear the native option buffer after copying and free every result. */
VaultNativeFinishResult vault_custody_quiz_begin(VaultNativeToken token);
VaultNativeFinishResult vault_custody_quiz_choose(VaultNativeToken token, uint64_t generation, uint8_t option_position);
VaultNativeFinishResult vault_custody_quiz_resume(VaultNativeToken token, uint64_t generation);
uint32_t vault_custody_quiz_return(VaultNativeToken token);
uint32_t vault_custody_abort(VaultNativeToken token);
/* Explicit selected-context disclosure. The kind is a local operation
 * selector, not a QR wire kind. Begin binds it and the exact
 * 32-byte UI intent, selected viewing generation and one original
 * 120-second deadline, native network epoch and viewing identity. Finish
 * returns canonical account CBOR (kind 1), or a fresh plain Orchard receive
 * address and the prepared PQ key-0 address, each with its matching local QR
 * matrix (kind 2). Kind 1 requires fresh account credential verification; kind
 * 2 uses viewing data only. This API accepts no seed,
 * protected record or passphrase. The 32-byte intent must be nonzero.
 * No unavailable-context fallback exists. */
VaultNativeLeaseResult vault_custody_export_begin(uint32_t kind,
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
/* The selected account QR with Quantum storage keys 0 and 1 (key 23).
 * Requires the 80-byte protected record from a fresh purpose-6 read. Its
 * one-use grant binds the exact record digest, selected wallet action, session
 * and deadline; cancellation, release, replacement and Lock withdraw it.
 * The call takes the grant before pointer/length validation. Hidden contexts
 * use their own native passphrase.
 * Caller keeps the bytes stable for the call and clears them afterward.
 * Receive-address display instead uses viewing-only export kind 2. */
VaultNativeFinishResult vault_custody_pq_account_qr(const uint8_t *payload, size_t len);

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

/* The one entry for OS lifecycle, Lock and hidden-close waiting. Native reports
 * an event with the facts it sees (VAULT_FACT_*), then runs the returned effects
 * from the lowest bit up. It keeps one timer and the replies it owes; Rust owns
 * order, waiting, retry and every answer.
 * now_ms is the sleep-inclusive monotonic clock. BACKGROUND takes no argument
 * and reads the delay Rust owns after policy persistence/readback. arg is a
 * ticket that still owes a reply or 0 for WAKE, 1 for USER_LOCK when the public
 * frame is already painted, 1 for LOCK_NOW when the screen can no longer show
 * private work, and 1 for DETACHED when the screen is destroyed, not replaced.
 * PERMISSION_REQUEST carries the OS camera authorization status, USER_LEAVE
 * takes no argument, and the other permission events carry the permission
 * ticket. Call it on the main thread, except ADMISSION, which any thread may ask, and
 * DRAIN, which the native worker runs. Any status but 0 admits nothing. */
typedef struct VaultLifecycleResult {
  uint32_t status;
  uint32_t effects; /* VAULT_LIFECYCLE_EFFECT_* */
  uint32_t reply; /* VAULT_LIFECYCLE_REPLY_* for the asked ticket, 0 while it waits */
  uint32_t flags; /* VAULT_LIFECYCLE_FLAG_* */
  uint64_t ticket; /* a USER_LOCK, CLOSE_HIDDEN or SETTLE that waits; else 0 */
  uint64_t wake_ms; /* 0: keep the timer; else replace it with WAKE in this many ms */
} VaultLifecycleResult;
VaultLifecycleResult vault_lifecycle_event(uint32_t event, uint64_t now_ms,
    uint32_t facts, uint64_t arg);

/* Local security log owned by Rust: ticket capture, source selection, bounded
 * FIFO queue (64), waiting cleared failures (saturated at 255) and delete
 * fence (retired inside wallet commit before the removal document write,
 * released only on exact unchanged-document cancellation).
 * Uses VaultLifecycleResult with effects == 0 and no new effect bits; when
 * flags & VAULT_SECURITY_FLAG_LOG_FLUSH is set, native dispatches
 * vault_security_log_flush on the dedicated log worker.
 * BEGIN: arg = source (ROUND_RESPONSE..PHRASE_PUBLISHED), returns ticket or 0.
 * END: arg = capture ticket, records on exact session/target match (epoch+1
 *   for PASSCODE_CHANGED).
 * CANCEL: arg = capture ticket, discards unused capture.
 * RECORD: arg = SETUP_CREATED or SETUP_RESTORED, standard vault only.
 * FLUSH_PENDING: arg = 0, queues waiting cleared failures when standard vault
 *   is reachable.
 * facts accepts only VAULT_FACT_FOREGROUND and VAULT_FACT_CLEANUP_FAULT. */
VaultLifecycleResult vault_security_event(uint32_t event, uint32_t facts,
    uint64_t arg, uint32_t local_day);
/* Records Flutter NETWORK or IGNORED signal bound to the exact 8-byte
 * selection session; queues any waiting cleared failures ahead of the signal
 * for a standard vault. */
VaultLifecycleResult vault_security_signal(uint32_t source,
    const uint8_t *session, size_t session_len, uint32_t local_day,
    uint32_t facts);
/* Drains queued writes on the dedicated log worker thread. Never call on the
 * main thread. */
uint32_t vault_security_log_flush(void);
/* Reads plaintext rows ([1][rows][kind, day BE32, count]...) on the dedicated
 * log worker thread after flushing queued writes and (for a standard vault)
 * waiting cleared failures. Free response once with vault_mobile_free. */
VaultNativeFinishResult vault_security_log_read(const uint8_t *session,
    size_t session_len, uint32_t local_day, uint32_t facts);

/* Camera permission. Native reports the OS authorization status on
 * PERMISSION_REQUEST, then runs the OS prompt phase the snapshot names; Android
 * arms the Dart handshake first, while iOS launches PROMPT directly. Native
 * reports the OS result or launch failure with the permission ticket. Rust
 * answers immediate statuses in REPLY_PERMISSION_* (busy and inactive keep BUSY
 * and INTERRUPTED), and an already authorized camera answers before busy
 * admission. PERMISSION_CHANGED asks native to read the snapshot, run its
 * arm/prompt/completion step, and acknowledge with EFFECTS_DONE whose arg sets
 * bit 63, carries the acknowledged snapshot phase in bits 60..62 and the ticket
 * below; Rust repeats the effect until that exact phase is acknowledged.
 * Pending permission blocks storage admissions and Lock until its OS callback
 * ends, and answers interrupted prompts with INTERRUPTED. */
typedef struct VaultPermissionSnapshot {
  uint64_t ticket;
  uint32_t phase; /* VAULT_PERMISSION_PHASE_* */
  uint32_t request_code; /* Android requestPermissions code; 0 when unused */
  uint32_t outcome; /* REPLY_PERMISSION_* or INTERRUPTED; 0 until complete */
} VaultPermissionSnapshot;
/* Zero selects the current permission; a nonzero value selects that ticket. */
VaultPermissionSnapshot vault_permission_snapshot(uint64_t ticket);

/* Credential operation owner. The additive surface keeps VaultFlowSnapshot
 * unchanged and owns one effect bit, CREDENTIAL_CHANGED (bit 30). Native reads
 * VaultCredentialSnapshot, executes the ordered VAULT_CREDENTIAL_ACTION_* bits,
 * reports the work result, and acknowledges the exact ticket and action
 * revision with vault_credential_ack_action; an old or foreign acknowledgement
 * is ignored. Rust repeats the effect until that acknowledgement. One worker
 * call, vault_credential_step, performs the wallet commit and ACK steps for
 * the current STEP action. The original 120-second deadline uses now_ms (the
 * sleep-inclusive clock) and is never renewed by a retry or rewind. Secrets
 * (PIN, password, unwrapped root) enter only through one bounded call, live in
 * zeroizing storage, and are consumed once; no secret appears in a snapshot,
 * effect, reply, log or debug output.
 *
 * vault_credential_submit carries a one-use token only; vault_credential_probe
 * is the one credential/candidate borrow. vault_credential_work returns
 * bounded work bytes from the exact live flow; vault_credential_work_done and
 * vault_credential_biometric_done accept only the current action revision.
 * Ending a setup or signing parent with vault_work_end cancels its active
 * credential child inside Rust. Every call replies with an explicit
 * VAULT_CREDENTIAL_OUTCOME_* code; native never derives an answer from effect
 * bits or a later phase read. */
typedef struct VaultCredentialSnapshot {
  uint64_t ticket; /* credential flow ticket; zero for an unknown ticket */
  uint32_t action; /* ordered VAULT_CREDENTIAL_ACTION_* bits */
  uint32_t revision; /* action revision acknowledged by vault_credential_ack_action */
  uint32_t outcome; /* VAULT_CREDENTIAL_OUTCOME_*; 0 while active */
} VaultCredentialSnapshot;
typedef struct VaultCredentialPrompt {
  uint32_t purpose; /* VAULT_CREDENTIAL_PURPOSE_* */
  uint32_t method; /* VAULT_CREDENTIAL_METHOD_* */
  uint32_t feedback; /* VAULT_CREDENTIAL_FEEDBACK_* */
  uint32_t reserved; /* zero */
  uint64_t delay_ms; /* remaining delay */
} VaultCredentialPrompt;
typedef struct VaultCredentialWork {
  uint32_t status; /* VaultNativeStatus value */
  uint32_t work; /* VAULT_CREDENTIAL_WORK_* */
  uint32_t revision; /* snapshot revision this work belongs to */
  uint32_t reserved; /* zero */
  VaultMobileBuffer bytes; /* owned; free with vault_mobile_free */
} VaultCredentialWork;
VaultCredentialSnapshot vault_credential_snapshot(uint64_t ticket);
VaultCredentialPrompt vault_credential_prompt(uint64_t ticket);
VaultCredentialWork vault_credential_work(uint64_t ticket);
/* One-use prompt token written to out[32]. */
uint32_t vault_credential_token(uint64_t ticket, uint8_t *out);
VaultLifecycleResult vault_credential_begin(uint64_t ticket, uint32_t kind,
    uint32_t purpose, uint64_t parent, uint32_t method,
    const uint8_t *intent, size_t intent_len,
    const uint8_t *session, size_t session_len,
    uint64_t now_ms, uint32_t facts, uint32_t expected_signing_policy,
    const uint8_t *clock, size_t clock_len);
VaultLifecycleResult vault_credential_submit(uint64_t ticket,
    const uint8_t *token, size_t token_len, uint64_t now_ms);
VaultLifecycleResult vault_credential_probe(uint64_t ticket,
    const uint8_t *credential, size_t credential_len,
    const uint8_t *candidate, size_t candidate_len, uint64_t now_ms);
VaultLifecycleResult vault_credential_work_done(uint64_t ticket, uint32_t work,
    uint32_t status, uint32_t revision, const uint8_t *bytes, size_t len,
    uint64_t now_ms);
VaultLifecycleResult vault_credential_prompt_done(uint64_t ticket,
    uint32_t reason, uint64_t now_ms);
VaultLifecycleResult vault_credential_biometric_done(uint64_t ticket,
    uint32_t revision, uint32_t outcome, uint64_t now_ms);
VaultLifecycleResult vault_credential_step(uint64_t ticket, uint64_t now_ms);
VaultLifecycleResult vault_credential_ack_action(uint64_t ticket, uint32_t revision,
    uint64_t now_ms);
VaultLifecycleResult vault_credential_cancel(uint64_t ticket, uint32_t reason,
    uint64_t now_ms);
/* Takes the one-use grant/continuation after a completed step exactly once. */
uint32_t vault_credential_take_grant(uint64_t ticket, uint8_t *out, uint64_t now_ms);
/* The process camera slot. One slot exists; native never names a scan alias.
 * vault_camera_reserve registers a view by live work ticket and view id and
 * returns the camera id in ticket. CAMERA_CHANGED tells native to read the
 * current camera with vault_camera_snapshot(0), run actions in the order listed
 * by VAULT_CAMERA_ACTION_* bits, acknowledge with the revisioned
 * CAMERA_EFFECTS_DONE event (id in low 32 bits, revision in high 32 bits), and
 * report CAMERA_CAPTURE_CLOSED/HIDDEN/DISPOSED/RELEASED facts. CAMERA_CLOSE
 * means close whatever camera this process holds without reading the snapshot;
 * it repeats until CAMERA_CAPTURE_CLOSED. Every action bit must be safe to run
 * twice: a repeat can arrive before its acknowledgement, and native executes
 * the snapshot actions in order then acknowledges the snapshot revision. An
 * old or unknown acknowledgement is ignored. A cleanup fault is sticky for the
 * process; an ordinary or handoff fault releases only after closed, hidden and
 * host release. */
typedef struct VaultCameraSnapshot {
  uint64_t ticket; /* camera id; zero without a capture */
  uint64_t consumer_epoch;
  uint32_t phase; /* VAULT_CAMERA_PHASE_* */
  uint32_t purpose; /* VAULT_CAMERA_PURPOSE_* */
  uint32_t actions; /* ordered VAULT_CAMERA_ACTION_* bits */
  uint32_t refusal; /* VaultNativeStatus value or 0 */
  uint32_t revision; /* action revision acknowledged by CAMERA_EFFECTS_DONE */
  uint32_t fault; /* VAULT_CAMERA_FAULT_* */
} VaultCameraSnapshot;
VaultCameraSnapshot vault_camera_snapshot(uint64_t camera);
VaultLifecycleResult vault_camera_reserve(uint64_t ticket, int64_t view_id,
    uint64_t now_ms, uint32_t facts);

/* Setup and recovery parent owner. The additive surface keeps
 * VaultFlowSnapshot unchanged and owns one effect bit, SETUP_CHANGED (bit 31).
 * Native reads VaultSetupSnapshot and executes its ordered
 * VAULT_SETUP_ACTION_* bit, calls vault_setup_work for the bounded step bytes,
 * reports the result and acknowledges the exact ticket and action revision
 * with vault_setup_ack; an old or foreign acknowledgement is ignored. Rust
 * repeats the effect until that acknowledgement. Events 81..=83 report setup
 * lifecycle results and carry only scalars; results that need an action
 * revision use the matching vault_setup_* call. Word, quiz and restore-input
 * bytes are borrowed only inside one call and wiped; no token, index, word,
 * quiz choice or credential appears in a snapshot, effect, reply or debug
 * value. The save deadline is 300 seconds on now_ms; a committed settlement
 * byte wins over a late failure code, cancellation or deadline. */
typedef struct VaultSetupSnapshot {
  uint64_t ticket; /* setup flow ticket; zero for an unknown ticket */
  uint32_t phase; /* VAULT_SETUP_PHASE_* */
  uint32_t action; /* ordered VAULT_SETUP_ACTION_* bit */
  uint32_t revision; /* action revision acknowledged by vault_setup_ack */
  uint32_t outcome; /* VAULT_SETUP_OUTCOME_* */
  uint32_t mode; /* VAULT_SETUP_MODE_* */
  uint32_t method; /* VAULT_SETUP_METHOD_* */
  uint32_t feedback; /* VAULT_SETUP_FEEDBACK_* */
  uint32_t round; /* quiz round 1..=24; zero outside quizReady */
  uint32_t tries_left; /* quiz tries 1..=3; zero outside quizReady */
  uint32_t quiz_end; /* 0 or the winning native cause */
  uint32_t cleanup; /* 0 none, 1 settled, 2 uncertain */
  uint32_t refusal; /* VAULT_SETUP_REFUSAL_* when failed */
  uint32_t flags; /* VAULT_SETUP_FLAG_* */
  uint32_t saving_revision; /* revision that entered saving */
  uint32_t reserved; /* zero */
} VaultSetupSnapshot;
typedef struct VaultSetupWork {
  uint32_t status; /* VaultNativeStatus value */
  uint32_t work; /* VAULT_SETUP_WORK_* */
  uint32_t revision; /* snapshot revision this work belongs to */
  uint32_t reserved; /* zero */
  VaultMobileBuffer bytes; /* owned; free with vault_mobile_free */
} VaultSetupWork;
VaultSetupSnapshot vault_setup_snapshot(uint64_t ticket);
VaultSetupWork vault_setup_work(uint64_t ticket);
VaultLifecycleResult vault_setup_begin(uint64_t ticket, uint32_t mode,
    uint64_t now_ms, uint32_t facts);
VaultLifecycleResult vault_setup_action(uint64_t ticket, uint32_t action,
    uint32_t revision, uint64_t value, uint64_t now_ms, uint32_t facts);
VaultLifecycleResult vault_setup_ack(uint64_t ticket, uint32_t revision);
/* Native retired the setup owners; facts carries CLEANUP_FAULT when the
 * retire did not confirm. */
VaultLifecycleResult vault_setup_effects_done(uint64_t ticket, uint32_t facts,
    uint64_t now_ms);
/* One-use recovery input token written to out[32]. */
uint32_t vault_setup_token(uint64_t ticket, uint8_t *out);
VaultLifecycleResult vault_setup_submit(uint64_t ticket,
    const uint8_t *token, size_t token_len,
    const uint8_t *indices, size_t indices_len, uint64_t now_ms);
VaultLifecycleResult vault_setup_work_done(uint64_t ticket, uint32_t work,
    uint32_t status, uint32_t revision, const uint8_t *bytes, size_t len,
    uint64_t now_ms);
VaultLifecycleResult vault_setup_erased(uint64_t ticket, uint32_t revision,
    uint32_t cause, uint8_t clean, uint64_t now_ms);

/* The receive-address check uses the same entry, from SCAN_START to
 * EFFECTS_DONE. arg is the live work ticket native registered for the check,
 * and the facts read are FOREGROUND and CLEANUP_FAULT. A nonzero status refuses
 * the event and locks nothing. FLOW_CHANGED asks native to read the snapshot;
 * refusal is the status the check closes with, 0 for a plain cancel. Native
 * ends the ticket after the phase reads CLOSED.
 *
 * The unified scan uses the same entry with UNIFIED_SCAN_START ..=
 * UNIFIED_EFFECTS_DONE on its own live work ticket. Native relays camera,
 * capture, selected-handoff and cancellation facts. Rust owns classification,
 * candidate bytes, selection mailbox and retirement. */
typedef struct VaultFlowSnapshot {
  uint32_t status;
  uint32_t kind; /* VAULT_UNIFIED_KIND_* */
  uint32_t phase; /* VAULT_FLOW_* or VAULT_UNIFIED_PHASE_* */
  uint32_t revision; /* selected mailbox revision, 0 without one */
  uint32_t unique_fragments;
  uint32_t expected_fragments;
  uint32_t guidance; /* VAULT_FLOW_CODE_* */
  uint32_t detected_network;
  uint32_t refusal; /* native status, or 0 */
  uint32_t flags; /* VAULT_FLOW_FLAG_* */
} VaultFlowSnapshot;
VaultFlowSnapshot vault_flow_snapshot(uint64_t ticket);
VaultFlowSnapshot vault_unified_flow_snapshot(uint64_t ticket);
uint32_t vault_unified_flow_state(uint64_t ticket);
uint64_t vault_unified_flow_progress(uint64_t ticket);
/* Static UTF-8 flow code names; never freed by the caller. */
uint32_t vault_flow_code_named(const uint8_t *name, size_t len);
uint32_t vault_flow_consume(uint64_t ticket, uint32_t revision);
VaultMobileBuffer vault_flow_selected_read(uint64_t ticket,
    const uint8_t *id, size_t id_len, const uint8_t *handle, size_t handle_len);
/* Applies one selected-request event. The reply's flags set
 * VAULT_LIFECYCLE_FLAG_SELECTED_MAILBOX only for scanProgress or scanReady
 * while this exact request's selected mailbox is live and not retired;
 * native may omit the direct sharedSpendEvent only then. error, revoked,
 * cleanupDelayed and ignored events leave the bit clear. */
VaultLifecycleResult vault_flow_selected_event(uint64_t ticket,
    const uint8_t *event, size_t len, const uint8_t *handle, size_t handle_len,
    uint64_t progress);
VaultMobileBuffer vault_flow_notice(uint64_t ticket);
VaultMobileBuffer vault_flow_notice_ios(uint64_t ticket);
VaultLifecycleResult vault_unified_report(uint64_t ticket, uint32_t report,
    uint32_t value, uint32_t extra);
/* One decoded QR text. Anything but an exact address keeps scanning. Rust
 * copies the first candidate; native keeps none. */
VaultLifecycleResult vault_flow_fragment(uint64_t ticket, const uint8_t *bytes,
    size_t len);

/* Native-only ephemeral BIP39 passphrase viewing context. The two UTF-8
 * entries are NFKD-normalized and compared inside Rust. Prepare consumes the
 * authenticated custody material before staging only viewing identity.
 * Commit keeps the installed base identity for background restoration. */
typedef struct VaultPassphraseContextBeginResult {
  uint32_t status;
  VaultNativeToken context;
} VaultPassphraseContextBeginResult;
typedef struct VaultPassphraseContextStateResult {
  uint32_t status;
  uint32_t kind; /* 0 unavailable, 1 base, 2 passphrase-derived */
  uint64_t generation; /* process-local viewing identity, not authorization */
} VaultPassphraseContextStateResult;
VaultPassphraseContextBeginResult vault_passphrase_context_begin(void);
uint32_t vault_passphrase_context_submit(VaultNativeToken context,
    const uint8_t *first, size_t first_len,
    const uint8_t *confirmation, size_t confirmation_len);
uint32_t vault_custody_passphrase_context_prepare(VaultNativeToken context,
    const uint8_t *payload, size_t len);
uint32_t vault_passphrase_context_commit(VaultNativeToken context);
/* Cancel only a pending open; preserve any current base-wallet request.
 * Selected hidden-context closure uses vault_session_transition. */
uint32_t vault_passphrase_context_cancel(VaultNativeToken context);
VaultPassphraseContextStateResult vault_passphrase_context_status(void);
/* Bounded address recognition and selected-context verification. Recognition
 * accepts at most 4096 bytes and is network-independent. Verification retains
 * at most 512 exact printable ASCII bytes and uses the installed paired viewing
 * signing-account context without authentication or seed access. */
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
  uint32_t sapling_state;
  uint32_t transparent_state;
  uint32_t unsupported_mask;
  uint32_t search_limit;
  uint32_t address_len;
  uint8_t original_address[512];
} VaultAddressVerificationResult;
/* Failure fields and the address tail are zero. Wrong-network and unsupported
 * address options are successful domain verdicts, not operational failures.
 * Call it on a worker for VAULT_LIFECYCLE_EFFECT_ADDRESS_VERIFY, then report
 * WORK_DONE on the main thread. It checks the address this ticket's scan kept.
 * Only the FLOW_PRESENTING phase permits showing the result. Erase owned result
 * copies after use. No UFVK/diversifier index is returned. */
VaultAddressVerificationResult vault_address_verify(uint64_t ticket);

/* Extra-word input capability and hidden-context owner. A one-use 32-byte
 * capability is copied to out[32] only in INPUT on a live ticket; snapshots,
 * effects and replies carry numbers only. All bytes are borrowed for one call
 * and zeroized by native on return. */
typedef struct VaultExtraWordSnapshot {
  uint64_t ticket;
  uint32_t phase; /* VAULT_EXTRA_WORD_PHASE_* */
  uint32_t action; /* VAULT_EXTRA_WORD_ACTION_* */
  uint32_t revision;
  uint32_t outcome; /* VAULT_EXTRA_WORD_OUTCOME_* */
  uint32_t feedback; /* VAULT_EXTRA_WORD_FEEDBACK_* */
  uint32_t flags; /* VAULT_EXTRA_WORD_FLAG_* */
  uint64_t close_ticket;
  uint64_t reserved;
} VaultExtraWordSnapshot;
typedef struct VaultAdditionSnapshot {
  uint64_t ticket;
  uint32_t phase; /* VAULT_ADDITION_PHASE_* */
  uint32_t action; /* VAULT_ADDITION_ACTION_* */
  uint32_t revision;
  uint32_t outcome; /* VAULT_ADDITION_OUTCOME_* */
  uint32_t flags; /* VAULT_ADDITION_FLAG_* */
  uint32_t reserved;
} VaultAdditionSnapshot;
VaultExtraWordSnapshot vault_extra_word_snapshot(uint64_t ticket);
VaultLifecycleResult vault_extra_word_begin(uint64_t ticket, uint64_t now_ms,
    uint32_t facts);
uint32_t vault_extra_word_token(uint64_t ticket, uint8_t *out);
VaultLifecycleResult vault_extra_word_submit(uint64_t ticket,
    const uint8_t *token, size_t token_len,
    const uint8_t *first, size_t first_len,
    const uint8_t *confirmation, size_t confirmation_len,
    uint64_t now_ms, uint32_t facts);
VaultLifecycleResult vault_extra_word_prepare(uint64_t ticket, uint32_t revision,
    const uint8_t *payload, size_t len, uint64_t now_ms);
VaultLifecycleResult vault_extra_word_commit(uint64_t ticket, uint32_t revision,
    uint64_t now_ms);
VaultLifecycleResult vault_extra_word_fail(uint64_t ticket, uint32_t revision,
    uint32_t outcome, uint64_t now_ms);
VaultLifecycleResult vault_extra_word_cancel(uint64_t ticket, uint64_t now_ms);
VaultLifecycleResult vault_extra_word_close(uint64_t ticket, uint64_t now_ms);
VaultLifecycleResult vault_extra_word_ack(uint64_t ticket, uint32_t revision,
    uint64_t now_ms);
VaultLifecycleResult vault_extra_word_effects_done(uint64_t ticket, uint32_t revision,
    uint32_t facts, uint64_t now_ms);
VaultAdditionSnapshot vault_addition_snapshot(uint64_t ticket);
VaultLifecycleResult vault_addition_begin(uint64_t ticket, uint32_t painted,
    uint64_t now_ms, uint32_t facts);
VaultLifecycleResult vault_addition_step(uint64_t ticket, uint32_t revision,
    uint64_t now_ms);
VaultLifecycleResult vault_addition_cancel(uint64_t ticket, uint64_t now_ms);
VaultLifecycleResult vault_addition_ack(uint64_t ticket, uint32_t revision,
    uint64_t now_ms);
VaultLifecycleResult vault_addition_effects_done(uint64_t ticket, uint32_t revision,
    uint32_t facts, uint64_t now_ms);

#ifdef __cplusplus
}
#endif

#endif
