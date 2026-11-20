package com.keplr.vizor.vault

internal enum class VaultUrMessageType(val nativeValue: Int) {
    ACCOUNT(1),
    SIGN_REQUEST(2),
    SIGN_RESPONSE(3),
    ROUND_REQUEST(4),
    ROUND_RESPONSE(5),
    BATCH_REQUEST(6),
    BATCH_RESPONSE(7),
    UNSUPPORTED_PROTOCOL(8),
    ;

    val isSigningRequest: Boolean
        get() = this == SIGN_REQUEST || this == ROUND_REQUEST || this == BATCH_REQUEST

    companion object {
        fun fromNative(value: Int): VaultUrMessageType? = entries.singleOrNull { it.nativeValue == value }
    }
}
