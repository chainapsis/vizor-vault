import Foundation

/// User-visible copy owned by the native iOS surfaces.
///
/// Keep secret values, protocol identifiers, diagnostics, and channel errors
/// out of this catalog. Template arguments are bounded public presentation
/// values only.
enum IOSNativeCopy {
  static var passwordEnterTitle: String { text("native_password_enter_title") }
  static var passwordCurrentTitle: String { text("native_password_current_title") }
  static var passwordSetTitle: String { text("native_password_set_title") }
  static var passwordConfirmTitle: String { text("native_password_confirm_title") }
  static var passwordDeleteTitle: String { text("native_password_delete_title") }
  static var usePassword: String { text("native_unlock_use_password") }
  static var usePIN: String { text("native_unlock_use_pin") }
  static var passwordRequirements: String { text("native_password_requirements") }
  static var close: String { text("native_close") }
  static var walletLockUnconfirmed: String { text("native_wallet_lock_unconfirmed") }
  static var passphraseSpaceWarning: String { text("native_passphrase_space_warning") }
  static var passphraseTooLongRetry: String { text("native_passphrase_too_long_retry") }
  static var biometricSetupLater: String { text("native_biometric_setup_later") }
  static func biometricSetupUnavailable(_ name: String) -> String {
    format("native_biometric_setup_unavailable", name)
  }
  static func biometricSetupNotEnrolled(_ name: String) -> String {
    format("native_biometric_setup_not_enrolled", name)
  }
  static func biometricSetupLockedOut(_ name: String) -> String {
    format("native_biometric_setup_locked_out", name)
  }

  private static func text(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: "Localizable")
  }

  private static func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: text(key), arguments: arguments)
  }

  static var cancel: String { text("native_cancel") }
  static var openWallet: String { text("native_passphrase_open") }
  static var recoveryCardRange: String { text("native_recovery_card_range") }
  static var recoveryCardTotal: String { text("native_recovery_card_total") }
  static var previousRecoveryWord: String { text("native_recovery_previous_word") }
  static var viewEnteredRecoveryWords: String { text("native_recovery_view_entered") }
  static func enteredRecoveryCount(_ count: Int) -> String { format("native_recovery_entered_count", count) }
  static var enteredRecoveryWords: String { text("native_recovery_entered_words") }
  static var recoveryWordInput: String { text("native_recovery_word_input") }
  static var recoveryContinue: String { text("native_recovery_continue") }

  static var phraseExpiry: String { text("native_phrase_expiry") }
  static var phraseTitle: String { text("native_phrase_title") }
  static var setupLockStep: String { text("native_recovery_step_lock") }
  static var setupBackupStep: String { text("native_recovery_step_backup") }
  static func setupProgress(step: Int, count: Int, name: String) -> String {
    format("native_recovery_step_progress", step, count, name)
  }
  static var setupPhrasePaper: String { text("native_recovery_setup_phrase_paper") }
  static var showSetupWords: String { text("native_recovery_setup_show_words") }
  static var setupPhraseNotice: String { text("native_recovery_setup_phrase_notice") }
  static var restorePhraseTitle: String { text("native_recovery_restore_phrase_title") }
  static var restorePhraseInstruction: String { text("native_recovery_restore_phrase_instruction") }
  static var setupPhraseTitle: String { text("native_recovery_setup_phrase_title") }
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
  static var passphraseTypoNote: String { text("native_passphrase_typo_note") }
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
  static var walletPINUnlockTitle: String { text("native_multi_wallet_pin_unlock_title") }
  static var walletPINNewWalletTitle: String { text("native_multi_wallet_pin_new_wallet_title") }
  static var walletPINUnlockPrompt: String { text("native_multi_wallet_pin_unlock_prompt") }
  static var walletPINUnlockDetail: String { text("native_multi_wallet_pin_unlock_detail") }
  static var walletPINAuthorizePrompt: String { text("native_multi_wallet_pin_authorize_prompt") }
  static var walletPINSignDetail: String { text("native_multi_wallet_pin_sign_detail") }
  static var walletPINAccountDetail: String { text("native_multi_wallet_pin_account_detail") }
  static func walletPINSignPaymentDetail(amount: String, address: String) -> String {
    format("native_multi_wallet_pin_sign_payment_detail", amount, address)
  }
  static func walletPINNumberedWalletName(_ number: Int) -> String {
    format("native_multi_wallet_numbered_wallet", number)
  }
  static func walletPINNamedPhraseDetail(_ name: String) -> String {
    format("native_multi_wallet_pin_named_phrase_detail", name)
  }
  static var walletPINPhraseDetail: String { text("native_multi_wallet_pin_phrase_detail") }
  static var walletPINUnlockNote: String { text("native_multi_wallet_pin_unlock_note") }
  static var walletPINWaitNote: String { text("native_multi_wallet_pin_wait_note") }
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
  static var writeDownRecoveryWordsPaper: String {
    text("native_recovery_write_paper")
  }
  static var writeDownRecoveryWordsWarning: String {
    text("native_recovery_write_warning")
  }
  static var wroteAllRecoveryWords: String { text("native_recovery_write_done") }
  static var protectingVault: String { text("native_recovery_protecting_title") }
  static var protectingVaultDetail: String {
    text("native_recovery_protecting_detail")
  }
  static func timeRemaining(minutes: Int, seconds: Int) -> String {
    format("native_recovery_time_remaining", minutes, seconds)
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
  static func backupQuizSelectWord(_ index: Int) -> String {
    String.localizedStringWithFormat(text("native_recovery_quiz_select"), index)
  }
  static var backupQuizInstructions: String { text("native_recovery_quiz_instructions") }
  static func backupQuizTries(_ remaining: Int) -> String {
    remaining == 1 ? text("native_recovery_quiz_one_try")
      : String.localizedStringWithFormat(text("native_recovery_quiz_tries"), remaining)
  }
  static var backupQuizCheckPaper: String { text("native_recovery_quiz_check_paper") }
  static var backupQuizCheckPaperBody: String { text("native_recovery_quiz_check_paper_body") }
  static var backupQuizShowWords: String { text("native_recovery_quiz_show_words") }
  static var confirmBackup: String { text("native_recovery_confirm_title") }
  static var confirmBackupHeading: String { text("native_recovery_confirm_heading") }
  static var confirmBackupSaved: String { text("native_recovery_confirm_saved") }
  static var seedPhraseCard: String { text("native_recovery_seed_phrase_card") }
  static func nextWord(_ position: Int) -> String {
    format("native_recovery_next_word", String(format: "%02d", position))
  }
  static func restoreWordPlaceholder(_ position: Int) -> String { format("native_recovery_word_placeholder", position) }
  static func restoreWordPosition(_ position: Int) -> String { format("native_recovery_word_position", position) }
  static var typeAWord: String { text("native_recovery_type_word") }
  static var confirmBackupAction: String { text("native_recovery_confirm_backup") }
  static var restartRestore: String { text("native_recovery_start_over") }
  static var invalidRecoveryPhrase: String {
    text("native_recovery_invalid_phrase")
  }
  static var showWordsAgain: String { text("native_recovery_show_words_again") }
  static var allWordsEntered: String { text("native_recovery_all_words_entered") }
  static func wordEntryProgress(count: Int, next: Int) -> String {
    format("native_recovery_entry_progress", count, next)
  }
  static func enterWord(_ position: Int) -> String {
    format("native_recovery_enter_word", position)
  }
  static var threeWordsEntered: String { text("native_recovery_three_words_entered") }
  static func wordAccepted(_ position: Int) -> String {
    format("native_recovery_word_accepted", position)
  }
  static var fullWordOrSuggestion: String {
    text("native_recovery_input_error")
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
  static var finishingOnPhone: String { text("native_wallet_finishing_message") }
  static var retirementAcknowledgment: String {
    text("native_retirement_acknowledgment")
  }

}
