package com.chainapsis.seal

internal object NativeBridge {
    init {
        System.loadLibrary("seal_mobile")
    }

    external fun call(payload: ByteArray): ByteArray

    // Direct native custody entry points. Never dispatch these over a channel.
    external fun beginNativeOperation(binding: ByteArray): ByteArray
    external fun nativeOperationStatus(lease: ByteArray): Int
    external fun abortNativeOperation(lease: ByteArray, reason: Int): Int
    external fun finishNativeOperation(lease: ByteArray, authenticated: ByteArray): ByteArray
    external fun vaultDictionary(): ByteArray
    external fun vaultCreate(): ByteArray
    external fun vaultRestore(words: ByteArray): ByteArray
    external fun vaultWords(token: ByteArray): ByteArray
    external fun vaultChallenge(token: ByteArray): ByteArray
    external fun vaultConfirm(token: ByteArray, answers: ByteArray): ByteArray
    external fun vaultAbort(token: ByteArray): Int
    external fun vaultExport(authenticated: ByteArray): ByteArray
    external fun vaultValidate(authenticated: ByteArray): Int
}
