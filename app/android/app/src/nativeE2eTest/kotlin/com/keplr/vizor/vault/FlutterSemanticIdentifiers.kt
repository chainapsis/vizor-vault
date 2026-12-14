package com.keplr.vizor.vault

/** Closed control roles exported by Flutter Semantics.identifier. */
internal sealed interface FlutterControlRole {
    val value: String
}

internal enum class FlutterControlId(override val value: String) : FlutterControlRole {
    SETUP_LOCK_METHOD_PIN("vault.setup.lock.method.pin"),
    SETUP_LOCK_METHOD_PASSWORD("vault.setup.lock.method.password"),
    SETUP_LOCK_BIOMETRICS_SWITCH("vault.setup.lock.biometrics.switch"),
    SETUP_LOCK_CONTINUE("vault.setup.lock.continue"),
    SETUP_BACKUP_REVEAL_WORDS("vault.setup.backup.reveal_words"),
    SETUP_BACKUP_SHOW_WORDS_AGAIN("vault.setup.backup.show_words_again"),
    SETUP_BACKUP_SAVE("vault.setup.backup.save"),
    SETUP_CREATE("vault.setup.create"),
    SETUP_RESTORE("vault.setup.restore"),
    SETUP_HOW_CONTINUE("vault.setup.how_continue"),
    SETUP_CHECK_PROTECTION("vault.setup.check_protection"),
    SETUP_CONFIRM_AIRPLANE("vault.setup.confirm_airplane"),
    SETUP_CONFIRM_PHONE_PASSCODE("vault.setup.confirm_phone_passcode"),
    SETUP_CONFIRM_OFFLINE("vault.setup.confirm_offline"),
    SETUP_CONFIRM_WIFI("vault.setup.confirm_wifi"),
    SETUP_CONFIRM_BLUETOOTH("vault.setup.confirm_bluetooth"),
    SETUP_CONFIRM_LOCATION("vault.setup.confirm_location"),
    SETUP_CONFIRM_UPDATE("vault.setup.confirm_update"),
    SETUP_CONFIRM_PAPER("vault.setup.confirm_paper"),
    SETUP_BACK_TO_CHECK("vault.setup.back_to_check"),
    SETTINGS_ENTRY("vault.settings.entry"),
    SETTINGS_NAME("vault.settings.name"),
    SETTINGS_NAME_INPUT("vault.settings.name.input"),
    SETTINGS_LOCK_WALLET("vault.settings.lock_wallet"),
    SETTINGS_UNLOCK_METHOD("vault.settings.unlock_method"),
    SETTINGS_SECURITY_LOG("vault.settings.security_log"),
    HOME_DISMISS_INTRODUCTION("vault.home.dismiss_introduction"),
    HOME_WALLET_NAME("vault.home.wallet_name"),
    HOME_CONNECTION_WARNING("vault.home.connection_warning"),
    HOME_IGNORE_CONNECTION_WARNING("vault.home.ignore_connection_warning"),
    HOME_UNLOCK("vault.home.unlock"),
    HOME_CONNECT_WALLET("vault.home.connect_wallet"),
    HOME_SHOW_MY_ADDRESS("vault.home.show_my_address"),
    RECEIVE_ADDRESS_ROTATE("vault.receive_address.rotate"),
    RECEIVE_ADDRESS_VALUE("vault.receive_address.value"),
    RECEIVE_ADDRESS_QR("vault.receive_address.qr"),
    HOME_CHECK_RECEIVE_ADDRESS("vault.home.check_receive_address"),
    ACTION_SCAN_REQUEST("vault.action.scan_request"),
    ACTION_SCAN_NEXT_REQUEST("vault.action.scan_next_request"),
    ACTION_SCAN_NEW_REQUEST("vault.action.scan_new_request"),
    ACTION_BACK("vault.action.back"),
    ACTION_CLOSE("vault.action.close"),
    ACTION_PAGE_CLOSE("vault.action.page_close"),
    ACTION_CLOSE_REQUEST("vault.action.close_request"),
    ACTION_CANCEL("vault.action.cancel"),
    REQUEST_CANCEL("vault.request.cancel"),
    ACTION_RETRY("vault.action.retry"),
    SETTINGS_RECHECK("vault.settings.recheck"),
    RETIREMENT_ENTRY("vault.retirement.entry"),
    RETIREMENT_APPROVE("vault.retirement.approve"),
    RETIREMENT_KEEP("vault.retirement.keep"),
    PASSPHRASE_ENTRY("vault.passphrase.entry"),
    PHRASE_ENTRY("vault.phrase.entry"),
    PHRASE_APPROVE("vault.phrase.approve"),
    PHRASE_CLOSE("vault.phrase.close"),
    RECOVERY_STEPS("vault.recovery.steps"),
    RECOVERY_EXPOSURE("vault.recovery.exposure"),
    ACCOUNT_EXPORT_APPROVE("vault.account_export.approve"),
    ACCOUNT_EXPORT_SHIELDED_ONLY("vault.account_export.shielded_only"),
    ACCOUNT_EXPORT_HIDE("vault.account_export.hide"),
    REVIEW_APPROVE("vault.review.approve"),
    REVIEW_TRANSACTION_DETAILS("vault.review.transaction_details"),
    REVIEW_DELEGATION_DETAILS("vault.review.delegation_details"),
    REVIEW_SUPPORT_DETAILS("vault.review.support_details"),
    RESPONSE_DONE("vault.response.done"),
    RESPONSE_HIDE_HOME("vault.response.hide_home"),
    QR_PAUSE("vault.qr.pause"),
    QR_PLAY("vault.qr.play"),
    QR_NEXT_FRAME("vault.qr.next_frame"),
}

/**
 * Roles expected only by excluded legacy harness lanes.
 *
 * The current product has no matching controls. Keeping these separate makes
 * those lanes fail closed without claiming a production semantics contract.
 */
internal enum class FlutterTestOnlyControlId(override val value: String) : FlutterControlRole {
    ACTION_HOME("vault.action.home"),
    ADDRESS_ENTRY("vault.address.entry"),
    ACTION_SCAN_ADDRESS("vault.action.scan_address"),
    RESPONSE_ACKNOWLEDGE("vault.response.acknowledge"),
}

internal class FlutterIndexedControlId private constructor(
    override val value: String,
) : FlutterControlRole {
    companion object {
        fun accountQrFrame(index: Int): FlutterIndexedControlId {
            require(index in 1..256)
            return FlutterIndexedControlId("vault.qr.account.frame.$index")
        }

        fun responseQrFrame(index: Int): FlutterIndexedControlId {
            require(index in 1..256)
            return FlutterIndexedControlId("vault.qr.response.frame.$index")
        }

        fun reviewOutputSummary(index: Int): FlutterIndexedControlId {
            require(index >= 0)
            return FlutterIndexedControlId("vault.review.output.$index.summary")
        }

        fun reviewOutputAddress(index: Int): FlutterIndexedControlId {
            require(index >= 0)
            return FlutterIndexedControlId("vault.review.output.$index.address")
        }
    }
}

internal enum class FlutterScreenId(val value: String) {
    SETUP_LOCK("vault.screen.setup_lock"),
    SETUP_BACKUP_INTRODUCTION("vault.screen.setup_backup_introduction"),
    SETUP_BACKUP_EXHAUSTED("vault.screen.setup_backup_exhausted"),
    SETUP_BACKUP_CONFIRMED("vault.screen.setup_backup_confirmed"),
    WELCOME("vault.screen.welcome"),
    HOME("vault.screen.home"),
    SETTINGS("vault.screen.settings"),
    REVIEW("vault.screen.review"),
    RESPONSE("vault.screen.response"),
    ACCOUNT_EXPORT("vault.screen.account_export"),
    ACCOUNT_QR("vault.screen.account_qr"),
    ADDRESS_SCAN("vault.screen.address_scan"),
    REQUEST_SCAN("vault.screen.request_scan"),
}
