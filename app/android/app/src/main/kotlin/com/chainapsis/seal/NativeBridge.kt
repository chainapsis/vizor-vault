package com.chainapsis.seal

internal object NativeBridge {
    init {
        System.loadLibrary("haze_mobile")
    }

    external fun call(payload: ByteArray): ByteArray

    // Direct native custody entry points. Never dispatch these over a channel.
    external fun beginNativeOperation(binding: ByteArray): ByteArray
    external fun beginIndependentBatchOperation(binding: ByteArray): ByteArray
    external fun beginLinkedTexOperation(binding: ByteArray): ByteArray
    external fun nativeOperationStatus(lease: ByteArray): Int
    external fun abortNativeOperation(lease: ByteArray, reason: Int): Int
    external fun finishNativeOperation(lease: ByteArray, authenticated: ByteArray): ByteArray
    external fun renderNativeResponse(lease: ByteArray, response: ByteArray): ByteArray
    external fun vaultDictionary(): ByteArray
    external fun vaultCreate(): ByteArray
    external fun vaultRestore(words: ByteArray): ByteArray
    external fun vaultWords(token: ByteArray): ByteArray
    external fun vaultChallenge(token: ByteArray): ByteArray
    external fun vaultConfirm(token: ByteArray, answers: ByteArray): ByteArray
    external fun vaultAbort(token: ByteArray): Int
    external fun vaultExport(authenticated: ByteArray): ByteArray
    external fun vaultExportTexExtension(authenticated: ByteArray): ByteArray
    external fun vaultBeginReviewScan(authenticated: ByteArray): ByteArray
    external fun vaultBeginMultipleRecipientReviewScan(authenticated: ByteArray): ByteArray
    external fun vaultBeginMixedPoolReviewScan(authenticated: ByteArray): ByteArray
    external fun vaultBeginLinkedTexReviewScan(authenticated: ByteArray): ByteArray
    external fun vaultBeginIndependentBatchReviewScan(authenticated: ByteArray): ByteArray
    external fun beginPhraseReveal(): ByteArray
    // Fixed status + 48 secret bytes, native-only; the caller must clear it.
    external fun revealVaultPhrase(handle: ByteArray, authenticated: ByteArray): ByteArray
    external fun beginAddressScan(): ByteArray
    external fun validateAddressCandidate(address: ByteArray): Int
    external fun verifyVaultAddress(handle: ByteArray, authenticated: ByteArray, address: ByteArray): ByteArray
    external fun cancelNativeHandle(handle: ByteArray): Int
    external fun vaultValidate(authenticated: ByteArray): Int
    external fun publishVaultRecord(directory: ByteArray, temporaryName: ByteArray): Int
    external fun beginVaultRemovalFiles(directory: ByteArray): ByteArray
    external fun stepVaultRemovalFiles(token: ByteArray, stage: Int): Int
    external fun closeVaultRemovalFiles(token: ByteArray): Int

    fun resetOwner(): Boolean {
        val packet = call("{\"op\":\"reset\"}".encodeToByteArray())
        try { return packet.size <= 128 && org.json.JSONObject(packet.toString(Charsets.UTF_8)).optBoolean("ok", false) }
        finally { packet.fill(0) }
    }
}
