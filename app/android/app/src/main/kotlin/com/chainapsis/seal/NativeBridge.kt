package com.chainapsis.seal

import java.nio.ByteBuffer

internal object NativeBridge {
    init {
        System.loadLibrary("vault_mobile")
    }

    external fun call(payload: ByteArray): ByteArray
    // Native-only PIN/root custody; never forwarded through MethodChannel.
    external fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray?
    external fun urMessageType(fragment: ByteArray): Int
    external fun signerNetwork(): Int
    external fun supportedNetworkUpgradeName(): String
    external fun qrLifetimePolicy(): ByteArray
    external fun qrLifetimePolicySet(kind: Int): ByteArray
    external fun oneTimeAddressVerificationPolicySet(enabled: Int): Int
    external fun networkState(): ByteArray
    external fun networkWalletRemoved(): Int
    external fun networkBindCurrent(generation: ByteArray): Int
    external fun networkSwitchBegin(target: Int, generation: ByteArray): ByteArray
    external fun networkSwitchPrepare(token: ByteArray, authenticated: ByteArray): Int
    external fun networkSwitchCommit(token: ByteArray): Int
    external fun networkSwitchCancel(token: ByteArray): Int

    fun signerNetworkName(): String = when (signerNetwork()) {
        1 -> "mainnet"
        2 -> "testnet"
        else -> throw VaultFailure(VaultFailureCode.NATIVE)
    }

    // Direct native custody entry points. Never dispatch these over a channel.
    external fun beginNativeOperation(binding: ByteArray): ByteArray
    external fun beginIndependentBatchOperation(binding: ByteArray): ByteArray
    external fun nativeOperationStatus(lease: ByteArray): Int
    external fun rollbackNativeOperation(lease: ByteArray): ByteArray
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
    external fun vaultSpendReview(handle: ByteArray): ByteArray
    external fun vaultIndependentBatchReview(handle: ByteArray): ByteArray
    external fun spendBegin(binding: ByteArray): ByteArray
    external fun spendBeginIndependentBatch(binding: ByteArray): ByteArray
    external fun vaultSpendFinish(lease: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun vaultIndependentBatchFinish(lease: ByteArray, authenticated: ByteBuffer): ByteArray
    external fun spendRenderResponse(lease: ByteArray, response: ByteArray): ByteArray
    external fun spendStatus(lease: ByteArray): Int
    external fun spendRollback(lease: ByteArray): ByteArray
    external fun spendAbort(lease: ByteArray): Int
    // Closed signing-round custody. All capabilities remain in Kotlin/native
    // memory and must never be serialized over a Flutter channel.
    external fun unifiedScanBegin(): ByteArray?
    external fun unifiedScanAdoptAddress(neutral: ByteArray, address: ByteArray): ByteArray?
    external fun unifiedScanAdoptSpend(neutral: ByteArray, fragment: ByteArray): ByteArray?
    external fun unifiedScanAdoptRound(neutral: ByteArray, fragment: ByteArray): ByteArray?
    external fun roundScanBegin(): ByteArray
    external fun roundScanFrame(scan: ByteArray, fragment: ByteArray): ByteArray
    external fun roundScanStatus(scan: ByteArray): ByteArray
    external fun roundCameraStopped(scan: ByteArray): ByteArray
    external fun roundAcknowledgeHidden(hidden: ByteArray): ByteArray
    external fun vaultRoundReview(review: ByteArray): ByteArray
    external fun roundApproveObserved(
        review: ByteArray,
        observedBinding: ByteArray,
        terminalCancel: ByteArray,
    ): ByteArray
    external fun roundRollback(lease: ByteArray): ByteArray
    external fun vaultRoundFinish(
        lease: ByteArray,
        terminalCancel: ByteArray,
        authenticated: ByteBuffer,
    ): ByteArray
    external fun roundRedisplay(display: ByteArray, acknowledgement: ByteArray): ByteArray
    external fun roundResponseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int): ByteArray
    external fun roundCancelIntake(scan: ByteArray): Int
    external fun roundConcealRequest(requestRetire: ByteArray): Int
    external fun roundTerminalCancel(terminalCancel: ByteArray): Int
    external fun vaultDictionary(): ByteArray
    external fun vaultCreate(): ByteArray
    external fun vaultCreateDice(): ByteArray
    external fun vaultDiceBaseWords(token: ByteArray): ByteArray
    // Success is status u32 BE plus authoritative count u16 BE. An error is
    // status only and must never overwrite the Kotlin count.
    external fun vaultDiceAppend(token: ByteArray, face: Int): ByteArray
    external fun vaultDiceUndo(token: ByteArray): ByteArray
    // 0 success, 17 too few rolls, 18 biased. The latter two keep the same
    // native draft live under its original deadline.
    external fun vaultDiceFinish(token: ByteArray): Int
    external fun vaultRestore(words: ByteArray): ByteArray
    external fun vaultCompleteRestore(token: ByteArray): ByteArray
    external fun vaultWords(token: ByteArray): ByteArray
    external fun vaultChallenge(token: ByteArray): ByteArray
    external fun vaultCheckConfirmation(token: ByteArray, answers: ByteArray): Long
    external fun vaultConfirm(token: ByteArray, answers: ByteArray): ByteArray
    external fun vaultAbort(token: ByteArray): Int
    external fun vaultExportBegin(kind: Int, intent: ByteArray): ByteArray
    external fun vaultExportFinish(token: ByteArray): ByteArray
    external fun vaultExportCancel(token: ByteArray): Int
    external fun vaultRenderAccount(account: ByteArray): ByteArray
    external fun vaultBeginReviewScan(): ByteArray
    external fun vaultBeginMultipleRecipientReviewScan(): ByteArray
    external fun vaultBeginIndependentBatchReviewScan(): ByteArray
    external fun beginPhraseReveal(): ByteArray
    // Fixed status + 48 secret bytes, native-only; the caller must clear it.
    external fun revealVaultPhrase(handle: ByteArray, authenticated: ByteArray): ByteArray
    external fun beginAddressScan(): ByteArray
    external fun classifyAddressCandidate(address: ByteArray): ByteArray
    external fun verifyVaultAddress(handle: ByteArray, address: ByteArray): ByteArray
    external fun cancelNativeHandle(handle: ByteArray): Int
    external fun vaultValidate(authenticated: ByteArray): Int
    // 0 selected network, 1 invalid, 11 another network.
    external fun vaultNetworkStatus(authenticated: ByteArray): Int
    external fun publishVaultFile(directory: ByteArray, temporaryName: ByteArray, target: Int): Int
    external fun beginVaultRemovalFiles(directory: ByteArray): ByteArray
    external fun stepVaultRemovalFiles(token: ByteArray, stage: Int): Int
    external fun closeVaultRemovalFiles(token: ByteArray): Int
    external fun viewingInstallBegin(): ByteArray
    external fun vaultViewingInstallPrepare(token: ByteArray, authenticated: ByteBuffer): Int
    external fun viewingInstallCommit(token: ByteArray): Int
    external fun viewingInstallCancel(token: ByteArray): Int
    external fun viewingInvalidate(): Int
    external fun viewingStatus(): Int
    external fun passphraseBegin(): ByteArray
    external fun passphraseSubmit(
        token: ByteArray,
        first: ByteBuffer,
        firstLength: Int,
        confirmation: ByteBuffer,
        confirmationLength: Int,
    ): Int
    external fun passphrasePrepare(token: ByteArray, protectedRecord: ByteBuffer): Int
    external fun passphraseCommit(token: ByteArray): Int
    external fun passphraseCancel(token: ByteArray): Int
    external fun passphraseCloseBegin(): ByteArray
    external fun passphraseCloseCommit(token: ByteArray): Int
    external fun passphraseStatus(): ByteArray

    fun resetOwner(): Boolean {
        val packet = call("{\"op\":\"reset\"}".encodeToByteArray())
        try { return packet.size <= 128 && org.json.JSONObject(packet.toString(Charsets.UTF_8)).optBoolean("ok", false) }
        finally { packet.fill(0) }
    }
}
