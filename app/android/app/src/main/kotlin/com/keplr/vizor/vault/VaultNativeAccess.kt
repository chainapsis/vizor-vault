package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal interface VaultNativeAccess {
    fun confirm(token: ByteArray, answers: ByteArray): ByteArray
    fun completeRestore(token: ByteArray): ByteArray
    fun validate(payload: ByteArray): Int
    fun networkStatus(payload: ByteArray): Int
    fun classifyAddressCandidate(address: ByteArray): ByteArray
    fun verifyAddress(handle: ByteArray, address: ByteArray): ByteArray
    fun revealPhrase(handle: ByteArray, payload: ByteArray): ByteArray
    fun roundFinish(lease: ByteArray, terminal: ByteArray, payload: ByteBuffer): ByteArray =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun roundConceal(requestRetire: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun roundTerminate(terminal: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun roundRollback(lease: ByteArray): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun networkPrepare(token: ByteArray, payload: ByteArray): Int = throw VaultFailure(VaultFailureCode.NATIVE)
    fun viewingInstallBegin(): ByteArray
    fun viewingInstallPrepare(token: ByteArray, payload: ByteBuffer): Int
    fun viewingInstallCommit(token: ByteArray): Int
    fun viewingInstallCancel(token: ByteArray): Int
    fun viewingInvalidate(): Int
    fun viewingStatus(): Int
    fun passphrasePrepare(token: ByteArray, payload: ByteBuffer): Int =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun pqAccountQr(payload: ByteBuffer): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun cancelHandle(handle: ByteArray): Int
}

internal object DirectVaultNativeAccess : VaultNativeAccess {
    override fun confirm(token: ByteArray, answers: ByteArray): ByteArray {
        require(answers.isEmpty())
        return NativeBridge.vaultCompleteCreation(token)
    }
    override fun completeRestore(token: ByteArray) = NativeBridge.vaultCompleteRestore(token)
    override fun validate(payload: ByteArray) = NativeBridge.vaultValidate(payload)
    override fun networkStatus(payload: ByteArray) = NativeBridge.vaultNetworkStatus(payload)
    override fun classifyAddressCandidate(address: ByteArray) = NativeBridge.classifyAddressCandidate(address)
    override fun verifyAddress(handle: ByteArray, address: ByteArray) = NativeBridge.verifyVaultAddress(handle, address)
    override fun revealPhrase(handle: ByteArray, payload: ByteArray) = NativeBridge.revealVaultPhrase(handle, payload)
    override fun roundFinish(lease: ByteArray, terminal: ByteArray, payload: ByteBuffer) = NativeBridge.vaultRoundFinish(lease, terminal, payload, android.os.SystemClock.elapsedRealtime())
    override fun roundConceal(requestRetire: ByteArray) = NativeBridge.roundConcealRequest(requestRetire)
    override fun roundTerminate(terminal: ByteArray) = NativeBridge.roundTerminalCancel(terminal)
    override fun roundRollback(lease: ByteArray) = NativeBridge.roundRollback(lease)
    override fun networkPrepare(token: ByteArray, payload: ByteArray) = NativeBridge.networkSwitchPrepare(token, payload)
    override fun viewingInstallBegin() = NativeBridge.viewingInstallBegin()
    override fun viewingInstallPrepare(token: ByteArray, payload: ByteBuffer) =
        NativeBridge.vaultViewingInstallPrepare(token, payload)
    override fun viewingInstallCommit(token: ByteArray) = NativeBridge.viewingInstallCommit(token)
    override fun viewingInstallCancel(token: ByteArray) = NativeBridge.viewingInstallCancel(token)
    override fun viewingInvalidate() = NativeBridge.viewingInvalidate()
    override fun viewingStatus() = NativeBridge.viewingStatus()
    override fun passphrasePrepare(token: ByteArray, payload: ByteBuffer) =
        NativeBridge.passphrasePrepare(token, payload)
    override fun pqAccountQr(payload: ByteBuffer) = NativeBridge.vaultPqAccountQr(payload)
    override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
}
