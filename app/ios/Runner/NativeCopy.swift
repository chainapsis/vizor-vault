import Foundation

/// User-visible copy owned by the native iOS surfaces.
///
/// Keep secret values, protocol identifiers, diagnostics, and channel errors
/// out of this catalog. Template arguments are bounded public presentation
/// values only.
enum IOSNativeCopy {
  static var close: String { text("native_close") }
  static var walletLockUnconfirmed: String { text("native_wallet_lock_unconfirmed") }
  static var passphraseSpaceWarning: String { text("native_passphrase_space_warning") }
  static var passphraseTooLongRetry: String { text("native_passphrase_too_long_retry") }
  static var passphraseUnlockDeniedRetry: String { text("native_passphrase_unlock_denied_retry") }
  static var passphraseUnlockUnavailable: String { text("native_passphrase_unlock_unavailable") }

  private static func text(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: "Localizable")
  }

  private static func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: text(key), arguments: arguments)
  }

  static var cancel: String { text("native_cancel") }
  static var openWallet: String { text("native_passphrase_open") }
  static var restoreWallet: String { text("native_recovery_restore_wallet") }
  static var recoveryWordInput: String { text("native_recovery_word_input") }

  static var phraseExpiry: String { text("native_phrase_expiry") }
  static var phraseUnlockTitle: String { text("native_phrase_unlock_title") }
  static var phraseUnlockBody: String { text("native_phrase_unlock_body") }
  static var phraseTitle: String { text("native_phrase_title") }
  static var hideRecoveryWords: String { text("native_phrase_hide") }
  static var phraseWarning: String {
    text("native_phrase_warning")
  }
  static var phraseVoiceOverWarning: String { text("native_phrase_voiceover_warning") }
  static var doneViewing: String { text("native_phrase_done") }
  static func recoveryWord(_ position: Int) -> String {
    format("native_recovery_word_number", position)
  }
  static func startingWord(_ position: Int) -> String {
    format("native_recovery_starting_word_number", position)
  }

  static var passphrase: String { text("native_passphrase_field") }
  static var confirmPassphrase: String { text("native_passphrase_confirmation_field") }
  static var passphraseTitle: String { text("native_passphrase_title") }
  static var passphraseExplanation: String {
    text("native_passphrase_body")
  }
  static var enterPassphrase: String { text("native_passphrase_hint") }
  static var enterPassphraseAgain: String { text("native_passphrase_confirmation_hint") }
  static var passphraseFinishBoth: String {
    text("native_passphrase_finish_both")
  }
  static var passphraseRequired: String { text("native_passphrase_required") }
  static var passphraseUnreadable: String { text("native_passphrase_unreadable") }
  static var passphrasesDoNotMatch: String { text("native_passphrase_mismatch") }
  static var passphraseInvalid: String { text("native_passphrase_invalid") }
  static var passphraseTooLong: String { text("native_passphrase_too_long") }
  static var tryPasscodeAgain: String { text("native_passphrase_try_passcode_again") }
  static var passphraseUnlockCancelled: String {
    text("native_passphrase_unlock_cancelled")
  }

  static var walletPINUnlockTitle: String { text("native_multi_wallet_pin_unlock_title") }
  static var walletPINNewWalletTitle: String { text("native_multi_wallet_pin_new_wallet_title") }
  static var walletPINDeleteTitle: String { text("native_multi_wallet_pin_delete_title") }
  static var walletPINUnlockPrompt: String { text("native_multi_wallet_pin_unlock_prompt") }
  static var walletPINSetPrompt: String { text("native_multi_wallet_pin_set_prompt") }
  static var walletPINConfirmPrompt: String { text("native_multi_wallet_pin_confirm_prompt") }
  static var walletPINDeletePrompt: String { text("native_multi_wallet_pin_delete_prompt") }
  static var walletPINSetDetail: String { text("native_multi_wallet_pin_set_detail") }
  static var walletPINConfirmDetail: String { text("native_multi_wallet_pin_confirm_detail") }
  static var walletPINDefaultWalletName: String {
    text("native_multi_wallet_pin_default_wallet_name")
  }
  static func walletPINDeleteDetail(walletName: String) -> String {
    format("native_multi_wallet_pin_delete_detail", walletName)
  }
  static var walletPINMismatch: String { text("native_multi_wallet_pin_mismatch") }
  static var walletPINDuplicate: String { text("native_multi_wallet_pin_duplicate") }
  static var walletPINBack: String { text("native_multi_wallet_pin_back") }
  static var walletPINDelete: String { text("native_multi_wallet_pin_delete") }
  static var walletPINSetup: String { text("native_multi_wallet_pin_setup") }
  static func walletPINProgress(_ count: Int) -> String {
    format("native_multi_wallet_pin_progress", count)
  }
  static func walletPINRetryCountdown(minutes: Int, seconds: Int) -> String {
    format("native_multi_wallet_pin_retry_countdown", minutes, seconds)
  }

  static var writeDownRecoveryWords: String { text("native_recovery_write_title") }
  static var writeDownRecoveryWordsDetail: String {
    text("native_recovery_write_body")
  }
  static var wroteAllRecoveryWords: String { text("native_recovery_write_done") }
  static var protectingVault: String { text("native_recovery_protecting_title") }
  static var protectingVaultDetail: String {
    text("native_recovery_protecting_detail")
  }
  static func timeRemaining(minutes: Int, seconds: Int) -> String {
    format("native_recovery_time_remaining", minutes, seconds)
  }
  static var wordsBeforeMixing: String { text("native_recovery_dice_base_title") }
  static var wordsBeforeMixingDetail: String {
    text("native_recovery_dice_base_body")
  }
  static var wordsBeforeMixingRecordDetail: String {
    text("native_recovery_dice_base_note")
  }
  static var wroteAllStartingWords: String {
    text("native_recovery_dice_base_done")
  }
  static var enterPhysicalDiceRolls: String { text("native_recovery_dice_title") }
  static var enterPhysicalDiceRollsDetail: String {
    text("native_recovery_dice_body")
  }
  static func diceFace(_ face: Int) -> String {
    format("native_recovery_dice_face", face)
  }
  static var undoLastRoll: String { text("native_recovery_dice_undo") }
  static var mixAndShowWalletBackup: String {
    text("native_recovery_dice_finish")
  }
  static func enterMinimumDiceRolls(_ count: Int) -> String {
    format("native_recovery_dice_too_few", count)
  }
  static var diceSequenceUneven: String {
    text("native_recovery_dice_restart")
  }
  static var diceFaceOverrepresented: String {
    text("native_recovery_dice_biased")
  }
  static var diceCheckLimit: String {
    text("native_recovery_dice_disclaimer")
  }
  static func diceRollCount(_ count: Int, minimum: Int) -> String {
    format("native_recovery_dice_count", count, minimum)
  }
  static var confirmationMismatch: String { text("native_recovery_confirmation_mismatch") }
  static var confirmationExhausted: String { text("native_recovery_confirmation_exhausted") }
  static var backupNotConfirmed: String { text("native_recovery_backup_not_confirmed") }
  static var createNewWallet: String { text("native_recovery_create_new_wallet") }
  static var backupConfirmed: String { text("native_recovery_backup_confirmed") }
  static var backupConfirmedDetail: String {
    text("native_recovery_backup_confirmed_body")
  }
  static var saveWallet: String { text("native_recovery_save_wallet") }
  static var confirmBackup: String { text("native_recovery_confirm_title") }
  static var confirmBackupDetail: String {
    text("native_recovery_confirm_body")
  }
  static var typeAWord: String { text("native_recovery_type_word") }
  static var keepCurrentWord: String { text("native_recovery_keep_current_word") }
  static func wordKept(_ position: Int) -> String {
    format("native_recovery_word_kept", position)
  }
  static var confirmBackupAction: String { text("native_recovery_confirm_backup") }
  static var checkRecoveryWords: String { text("native_recovery_review_title") }
  static var checkRecoveryWordsDetail: String {
    text("native_recovery_review_body")
  }
  static var fixWordToContinue: String { text("native_recovery_fix_to_continue") }
  static var invalidRecoveryPhrase: String {
    text("native_recovery_invalid_phrase")
  }
  static var showWordsAgain: String { text("native_recovery_show_words_again") }
  static func replaceWord(_ position: Int) -> String {
    format("native_recovery_replace_word", position)
  }
  static var allWordsEntered: String { text("native_recovery_all_words_entered") }
  static func wordEntryProgress(count: Int, next: Int) -> String {
    format("native_recovery_entry_progress", count, next)
  }
  static func enterWord(_ position: Int) -> String {
    format("native_recovery_enter_word", position)
  }
  static var threeWordsEntered: String { text("native_recovery_three_words_entered") }
  static func wordReplaced(_ position: Int) -> String {
    format("native_recovery_word_replaced", position)
  }
  static func wordAccepted(_ position: Int) -> String {
    format("native_recovery_word_accepted", position)
  }
  static var fullWordOrSuggestion: String {
    text("native_recovery_input_error")
  }
  static func replaceWordHint(_ position: Int) -> String {
    format("native_recovery_replace_word_hint", position)
  }

  static var retirementTitle: String { text("native_retirement_title") }
  static var retirementDetail: String {
    text("native_retirement_body")
  }
  static var retirementExposureWarning: String {
    text("native_retirement_exposure_warning")
  }
  static var retirementCopiesDetail: String {
    text("native_retirement_scope")
  }
  static var unchecked: String { text("native_common_unchecked") }
  static var checked: String { text("native_common_checked") }
  static var removeWallet: String { text("native_retirement_remove") }
  static var keepWallet: String { text("native_retirement_keep") }
  static var retirementAuthenticationCancelled: String { text("native_retirement_auth_cancelled") }
  static var retirementAuthenticationFailed: String { text("native_retirement_auth_failed") }
  static var retirementAuthenticationLocked: String { text("native_retirement_auth_locked") }
  static var retirementAuthenticationTimeout: String { text("native_retirement_auth_timeout") }
  static var retirementAuthenticationUnavailable: String { text("native_retirement_auth_unavailable") }
  static var retirementUnlock: String {
    text("native_retirement_unlock")
  }
  static var finishingOnPhone: String { text("native_wallet_finishing_message") }
  static var retirementAcknowledgment: String {
    text("native_retirement_acknowledgment")
  }

  static var qrAutoCloseAuthenticationReason: String {
    text("native_auth_qr_auto_close")
  }
  static var retirementAuthenticationReason: String {
    text("native_auth_retirement")
  }
  static var unlockWalletAuthenticationReason: String {
    text("native_auth_network_entry")
  }
  static var unlockVaultAuthenticationReason: String {
    text("native_auth_viewing_install")
  }
  static var signingAuthenticationReason: String {
    text("native_auth_sign_transaction")
  }
  static var passphraseAuthenticationReason: String {
    text("native_auth_open_passphrase_wallet")
  }
  static var phraseAuthenticationReason: String {
    text("native_auth_view_recovery_words")
  }
}
