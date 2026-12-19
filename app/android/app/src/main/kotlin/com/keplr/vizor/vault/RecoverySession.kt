package com.keplr.vizor.vault

internal interface RecoveryNative {
    fun dictionary(): ByteArray
    fun create(): ByteArray
    fun restore(indices: ByteArray): ByteArray
    fun words(token: ByteArray): ByteArray
    fun beginQuiz(token: ByteArray): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)
    fun chooseQuiz(token: ByteArray, generation: Long, option: Int): ByteArray =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun returnQuiz(token: ByteArray): Int = 7
    fun resumeQuiz(token: ByteArray, generation: Long): ByteArray =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun abort(token: ByteArray): Int
    fun reset(): Boolean
}

internal class DirectRecoveryNative(private val resetIfOwned: () -> Boolean) : RecoveryNative {
    override fun dictionary() = NativeBridge.vaultDictionary()
    override fun create() = NativeBridge.vaultCreate()
    override fun restore(indices: ByteArray) = NativeBridge.vaultRestore(indices)
    override fun words(token: ByteArray) = NativeBridge.vaultWords(token)
    override fun beginQuiz(token: ByteArray) = NativeBridge.vaultQuizBegin(token)
    override fun chooseQuiz(token: ByteArray, generation: Long, option: Int) =
        NativeBridge.vaultQuizChoose(token, generation, option)
    override fun returnQuiz(token: ByteArray) = NativeBridge.vaultQuizReturn(token)
    override fun resumeQuiz(token: ByteArray, generation: Long) = NativeBridge.vaultQuizResume(token, generation)
    override fun abort(token: ByteArray) = NativeBridge.vaultAbort(token)
    override fun reset() = resetIfOwned()
}
