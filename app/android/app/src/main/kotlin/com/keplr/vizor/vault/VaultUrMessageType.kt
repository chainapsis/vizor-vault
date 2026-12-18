package com.keplr.vizor.vault

internal enum class VaultUrMessageType(val nativeValue: Int) {
    ACCOUNT(1),
    ROUND_REQUEST(4),
    ROUND_RESPONSE(5),
    UNSUPPORTED_PROTOCOL(8),
    RETIRED_PROTOCOL(9),
    ;

    companion object {
        fun fromNative(value: Int): VaultUrMessageType? = entries.singleOrNull { it.nativeValue == value }
    }
}
