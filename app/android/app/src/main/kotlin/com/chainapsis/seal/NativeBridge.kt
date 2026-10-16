package com.chainapsis.seal

import java.nio.ByteBuffer

internal object NativeBridge {
    init {
        System.loadLibrary("seal_mobile")
    }

    external fun call(payload: ByteArray): ByteArray
    external fun signerNetwork(): Int

    fun signerNetworkName(): String = when (signerNetwork()) {
        1 -> "mainnet"
        2 -> "testnet"
        else -> throw VaultFailure(VaultFailureCode.NATIVE)
    }

    // Direct native custody entry points. Never dispatch these over a channel.
    external fun beginNativeOperation(binding: ByteArray): ByteArray
    external fun beginIndependentBatchOperation(binding: ByteArray): ByteArray
    external fun beginLinkedTexOperation(binding: ByteArray): ByteArray
    external fun beginTransparentOperation(binding: ByteArray): ByteArray
    external fun nativeOperationStatus(lease: ByteArray): Int
    external fun abortNativeOperation(lease: ByteArray, reason: Int): Int
    external fun finishNativeOperation(lease: ByteArray, authenticated: ByteArray): ByteArray
    external fun renderNativeResponse(lease: ByteArray, response: ByteArray): ByteArray
    // Schema-2 shared-spend custody. Protected bytes cross JNI only in a
    // direct native buffer and are never returned to Dart or serialized.
    external fun spendScanBegin(): ByteArray
    external fun spendScanFrame(handle: ByteArray, fragment: ByteArray): ByteArray
    external fun spendCameraStopped(handle: ByteArray): Int
    external fun spendPhase(token: ByteArray): ByteArray
    external fun spendRequestProfile(token: ByteArray): Int
    external fun vaultSpendReview(handle: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun vaultLinkedTexReview(handle: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun vaultTransparentOperationReview(handle: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun spendBegin(binding: ByteArray): ByteArray
    external fun vaultSpendFinish(lease: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun vaultLinkedTexFinish(lease: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun vaultTransparentOperationFinish(lease: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun spendRenderResponse(lease: ByteArray, response: ByteArray): ByteArray
    external fun spendStatus(lease: ByteArray): Int
    external fun spendAbort(lease: ByteArray): Int
    external fun vaultDictionary(): ByteArray
    external fun vaultCreate(): ByteArray
    external fun vaultRestore(words: ByteArray): ByteArray
    external fun vaultWords(token: ByteArray): ByteArray
    external fun vaultChallenge(token: ByteArray): ByteArray
    external fun vaultConfirm(token: ByteArray, answers: ByteArray): ByteArray
    external fun vaultAbort(token: ByteArray): Int
    external fun vaultExport(authenticated: ByteArray): ByteArray
    external fun vaultExportPairingContext(authenticated: ByteArray): ByteArray
    external fun vaultRenderPairingContext(pairing: ByteArray): ByteArray
    external fun vaultBeginReviewScan(authenticated: ByteArray): ByteArray
    external fun vaultBeginMultipleRecipientReviewScan(authenticated: ByteArray): ByteArray
    external fun vaultBeginIndependentBatchReviewScan(authenticated: ByteArray): ByteArray
    external fun beginPhraseReveal(): ByteArray
    // Fixed status + 48 secret bytes, native-only; the caller must clear it.
    external fun revealVaultPhrase(handle: ByteArray, authenticated: ByteArray): ByteArray
    external fun beginAddressScan(): ByteArray
    external fun validateAddressCandidate(address: ByteArray): Int
    external fun verifyVaultAddress(handle: ByteArray, authenticated: ByteArray, address: ByteArray): ByteArray
    external fun cancelNativeHandle(handle: ByteArray): Int
    external fun vaultValidate(authenticated: ByteArray): Int
    // 0 build network, 1 invalid, 11 another network, 12 adoption required.
    external fun vaultNetworkStatus(authenticated: ByteArray): Int
    external fun publishVaultFile(directory: ByteArray, temporaryName: ByteArray, target: Int): Int
    external fun beginVaultRemovalFiles(directory: ByteArray): ByteArray
    external fun stepVaultRemovalFiles(token: ByteArray, stage: Int): Int
    external fun closeVaultRemovalFiles(token: ByteArray): Int

    fun resetOwner(): Boolean {
        val packet = call("{\"op\":\"reset\"}".encodeToByteArray())
        try { return packet.size <= 128 && org.json.JSONObject(packet.toString(Charsets.UTF_8)).optBoolean("ok", false) }
        finally { packet.fill(0) }
    }
}
