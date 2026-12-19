package com.keplr.vizor.vault

import java.nio.ByteBuffer

// Public synthetic dictionary and word indices. This is not a BIP39 or device
// test; native ABI tests independently verify the real dictionary and checksum.
internal class SyntheticRecoveryNative : RecoveryNative {
    val dictionaryWords = (0 until 2048).map { index ->
        charArrayOf(('a'.code + index / 384).toChar(), 'a',
            ('a'.code + index % 384 / 26).toChar(), ('a'.code + index % 384 % 26).toChar()).concatToString()
    }
    val packets = mutableListOf<ByteArray>()
    val tokenReferences = mutableListOf<ByteArray>()
    var owned = false
    var creates = 0
    var restores = 0
    var challenges = 0
    var aborts = 0
    var resets = 0
    var restoreStatus = 0
    var tokenBytes = 32
    var wordReads = 0
    var wordValue = 0
    var wordBytes = 48
    var abortStatus = 0
    var resetSucceeds = true
    var inputReference: ByteArray? = null
    var submittedIndices: ByteArray? = null

    fun packet(bytes: ByteArray, status: Int = 0): ByteArray =
        (ByteBuffer.allocate(4 + bytes.size).putInt(status).put(bytes).array()).also { packets.add(it) }
    override fun dictionary() = packet(dictionaryWords.joinToString("\n").encodeToByteArray())
    override fun create(): ByteArray {
        creates++
        if (owned) return packet(byteArrayOf(), 4)
        owned = true
        return packet(ByteArray(tokenBytes) { (6 + creates).toByte() })
    }
    override fun restore(indices: ByteArray): ByteArray {
        restores++
        inputReference = indices
        submittedIndices = indices.copyOf()
        if (restoreStatus != 0) return packet(byteArrayOf(), restoreStatus)
        owned = true
        return packet(ByteArray(tokenBytes) { 9 })
    }
    override fun words(token: ByteArray): ByteArray {
        wordReads++
        tokenReferences.add(token)
        return packet(ByteBuffer.allocate(48).apply { repeat(24) { putShort(wordValue.toShort()) } }.array().copyOf(wordBytes))
    }
    var quizIndex = 0
    var quizGeneration = 0L
    var remaining = 3
    var quizChoices = 0
    var returnQuizStatus = 0

    override fun beginQuiz(token: ByteArray): ByteArray {
        tokenReferences.add(token)
        challenges++
        quizIndex = 0
        remaining = 3
        return quizPacket(0)
    }

    override fun chooseQuiz(token: ByteArray, generation: Long, option: Int): ByteArray {
        tokenReferences.add(token)
        check(owned && remaining > 0 && generation == quizGeneration && option in 0..4)
        quizChoices++
        if (option != 0) {
            remaining--
            return quizPacket(if (remaining == 0) 3 else 2)
        }
        if (quizIndex == 23) return quizPacket(4)
        quizIndex++
        return quizPacket(1)
    }

    override fun returnQuiz(token: ByteArray): Int {
        tokenReferences.add(token)
        check(owned && remaining == 0)
        return returnQuizStatus
    }
    override fun resumeQuiz(token: ByteArray, generation: Long): ByteArray {
        tokenReferences.add(token)
        check(owned && remaining > 0 && generation == quizGeneration)
        return quizPacket(5)
    }

    private fun quizPacket(outcome: Int): ByteArray = packet(ByteBuffer.allocate(22).apply {
        put(1.toByte()).put(outcome.toByte()).put(quizIndex.toByte()).put(remaining.toByte())
        putLong(++quizGeneration)
        repeat(5) { option ->
            val word = when {
                outcome in 3..4 -> 0
                option == 0 -> wordValue
                else -> option * 384
            }
            putShort(word.toShort())
        }
    }.array())

    override fun abort(token: ByteArray): Int {
        tokenReferences.add(token)
        aborts++
        if (abortStatus == 0 || abortStatus == 5) owned = false
        return abortStatus
    }
    override fun reset(): Boolean {
        resets++
        if (resetSucceeds) owned = false
        return resetSucceeds
    }
}
