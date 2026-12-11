package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal interface RecoveryNative {
    fun dictionary(): ByteArray
    fun create(): ByteArray
    fun restore(indices: ByteArray): ByteArray
    fun words(token: ByteArray): ByteArray
    fun beginQuiz(token: ByteArray): ByteArray =
        throw VaultFailure(VaultFailureCode.NATIVE)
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

/// Native-only secret state. There is no text-input connection, phrase String,
/// serialization, or getter for a complete phrase/answer buffer.
internal class AndroidRecoverySession(
    private val native: RecoveryNative,
    private val now: () -> Long,
    val mode: Mode,
) : AutoCloseable {
    enum class Mode { CREATE, RESTORE }
    enum class Phase {
        ENTERING, REVEALING, CONFIRMING,
        READY_TO_PROTECT,
        EXHAUSTED, COMMITTING, CLOSED,
    }
    val dictionary: List<String>
    var workDeadline: Long? = null
        private set
    var phase = when (mode) {
        Mode.CREATE -> Phase.REVEALING
        Mode.RESTORE -> Phase.ENTERING
    }
        private set
    var selectedCount = 0
        private set
    var prefixLength = 0
        private set

    private val indices = ByteArray(48)
    private val prefix = CharArray(8)
    private val quizOptions = ByteArray(10)
    var quizGeneration = 0L
        private set
    var quizIndex: Int? = null
        private set
    var quizTriesLeft = 3
        private set
    var quizWrong = false
        private set
    private var quizComplete = false
    private var token: ByteArray? = null
    private var cleanupFailed = false
    private var wordDisplayConsumed = false

    init {
        val data = payload(native.dictionary(), null, 20 * 1024)
        dictionary = try {
            val words = data.toString(Charsets.US_ASCII).trimEnd('\n').split('\n')
            if (words.size != 2048 || words.toSet().size != 2048 ||
                words != words.sorted() || words.any { it.length !in 1..8 || it.any { c -> c !in 'a'..'z' } }) {
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
            words
        } finally { data.fill(0) }
        if (mode == Mode.CREATE) {
            try {
                takeDraft { native.create() }
            } catch (failure: Exception) {
                val released = runCatching { close() }.isSuccess
                throw if (released) failure else VaultFailure(VaultFailureCode.STORAGE)
            }
        }
    }

    fun requireLive() {
        if (phase == Phase.CLOSED) throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    fun type(letter: Char) {
        requireInput()
        if (!canEnter) return
        if (letter !in 'a'..'z' || prefixLength >= prefix.size) return
        prefix[prefixLength++] = letter
    }

    fun replacePrefix(value: CharSequence) {
        requireInput()
        if (value.length > prefix.size || value.any { it !in 'a'..'z' }) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        if (!canEnter && value.isNotEmpty()) throw VaultFailure(VaultFailureCode.CORRUPT)
        val unchanged = value.length == prefixLength && value.indices.all { prefix[it] == value[it] }
        if (unchanged) return
        erasePrefix()
        value.forEach { prefix[prefixLength++] = it }
    }

    fun eraseLast() {
        requireInput()
        if (prefixLength > 0) {
            prefix[--prefixLength] = '\u0000'
        }
        else if (phase == Phase.ENTERING && selectedCount > 0) {
            selectedCount--
            indices[selectedCount * 2] = 0
            indices[selectedCount * 2 + 1] = 0
        }
    }

    fun candidates(): List<Int> {
        requireInput()
        if (prefixLength == 0) return emptyList()
        if (!canEnter) return emptyList()
        return dictionary.indices.asSequence().filter { index ->
            val word = dictionary[index]
            word.length >= prefixLength && (0 until prefixLength).all { word[it] == prefix[it] }
        }.take(6).toList()
    }

    fun select(index: Int) {
        requireInput()
        if (index !in candidates()) throw VaultFailure(VaultFailureCode.CORRUPT)
        if (selectedCount >= 24) throw VaultFailure(VaultFailureCode.CORRUPT)
        val offset = selectedCount++ * 2
        indices[offset] = (index ushr 8).toByte()
        indices[offset + 1] = index.toByte()
        erasePrefix()
    }

    // The word-display packet builder resolves one public dictionary entry at a
    // time. It never receives the phrase, entropy or a joined recovery string.
    fun wordIndex(position: Int): Int? {
        requireLive()
        if (phase !in setOf(Phase.ENTERING, Phase.REVEALING) ||
            position !in 0 until selectedCount) return null
        return readIndex(indices, position)
    }

    fun drawPrefix(draw: (CharArray, Int) -> Unit) {
        requireInput()
        draw(prefix, prefixLength)
    }

    fun inputPosition(): Int? {
        requireInput()
        return selectedCount.takeIf { it < 24 }
    }

    val readyForConfirmation: Boolean
        get() = phase == Phase.ENTERING && selectedCount == 24 &&
            prefixLength == 0

    fun restartRestore() {
        requireInput()
        if (!readyForConfirmation || token != null) throw VaultFailure(VaultFailureCode.CANCELLED)
        indices.fill(0)
        selectedCount = 0
        erasePrefix()
    }

    fun beginConfirmation() {
        requireLive()
        if (mode != Mode.RESTORE || !readyForConfirmation) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        // Keep the native indices until the user restarts or validation succeeds.
        takeDraft { native.restore(indices) }
        indices.fill(0)
        selectedCount = 0
        erasePrefix()
        phase = Phase.READY_TO_PROTECT
    }

    /** One borrowed Flutter submission; Rust remains the checksum authority. */
    fun adoptRestoreIndices(ownedByChannel: ByteArray) {
        requireLive()
        if (mode != Mode.RESTORE || phase != Phase.ENTERING || selectedCount != 0 || token != null ||
            ownedByChannel.size != 48 || (0 until 24).any { readIndex(ownedByChannel, it) >= 2048 })
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        ownedByChannel.copyInto(indices)
        selectedCount = 24
        try {
            beginConfirmation()
        } catch (failure: Exception) {
            // Only a checksum rejection stays ready for the owner's restart;
            // every other failure ends this one-shot submission.
            if ((failure as? VaultFailure)?.code != VaultFailureCode.CORRUPT) {
                indices.fill(0)
                selectedCount = 0
            }
            throw failure
        }
    }

    fun startQuiz() {
        requireLive()
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        if (mode != Mode.CREATE || phase != Phase.REVEALING) throw VaultFailure(VaultFailureCode.CANCELLED)
        try {
            acceptQuiz(native.beginQuiz(current), previousIndex = null)
            indices.fill(0)
            selectedCount = 0
        } catch (failure: Exception) {
            close()
            throw failure
        }
    }

    fun consumeDisplayWords() {
        requireLive()
        if (mode != Mode.CREATE || phase != Phase.REVEALING || selectedCount != 0 || wordDisplayConsumed)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        wordDisplayConsumed = true
        try { readWords() } catch (failure: Exception) {
            val released = runCatching { close() }.isSuccess
            throw if (released) failure else VaultFailure(VaultFailureCode.STORAGE)
        }
    }

    fun clearDisplayWords() { indices.fill(0); selectedCount = 0 }

    fun discardDisplayChoices() { quizOptions.fill(0) }

    fun resumeDisplay() {
        requireLive()
        if (mode != Mode.CREATE) throw VaultFailure(VaultFailureCode.CANCELLED)
        try {
            when {
                phase == Phase.REVEALING -> {
                    clearDisplayWords()
                    wordDisplayConsumed = false
                }
                phase == Phase.CONFIRMING && quizIndex != null -> {
                    val current = token ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                    acceptQuiz(native.resumeQuiz(current, quizGeneration), quizIndex, resuming = true)
                }
                quizVerified || phase == Phase.EXHAUSTED -> Unit
                else -> throw VaultFailure(VaultFailureCode.CANCELLED)
            }
        } catch (failure: Exception) {
            close()
            throw failure
        }
    }

    fun quizOption(position: Int): String? {
        if (phase != Phase.CONFIRMING || quizIndex == null || position !in 0..4) return null
        return dictionary[readIndex(quizOptions, position)]
    }

    fun takeQuizChoices(): ByteArray {
        requireLive()
        if (phase != Phase.CONFIRMING || quizIndex == null) throw VaultFailure(VaultFailureCode.CANCELLED)
        return quizOptions.copyOf().also { quizOptions.fill(0) }
    }

    fun chooseQuiz(generation: Long, position: Int) {
        val index = quizIndex ?: return
        val current = token ?: return
        if (generation != quizGeneration || phase != Phase.CONFIRMING || position !in 0..4) return
        try {
            acceptQuiz(native.chooseQuiz(current, generation, position), previousIndex = index)
        } catch (failure: Exception) {
            close()
            throw failure
        }
    }

    fun returnToQuizWords() {
        requireLive()
        if (mode != Mode.CREATE || phase != Phase.EXHAUSTED) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (native.returnQuiz(current) != 0) throw VaultFailure(VaultFailureCode.NATIVE)
        } catch (failure: Exception) {
            val released = runCatching { close() }.isSuccess
            throw if (released) failure else VaultFailure(VaultFailureCode.STORAGE)
        }
        quizOptions.fill(0)
        quizIndex = null
        quizTriesLeft = 3
        quizWrong = false
        phase = Phase.REVEALING
        wordDisplayConsumed = false
    }

    private fun acceptQuiz(packet: ByteArray, previousIndex: Int?, resuming: Boolean = false) {
        val bytes = payload(packet, 22)
        try {
            val outcome = bytes[1].toInt()
            val index = bytes[2].toInt()
            val attempts = bytes[3].toInt()
            val generation = ByteBuffer.wrap(bytes, 4, 8).long
            if (bytes[0].toInt() != 1 || index !in 0..23 || generation <= quizGeneration) {
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
            val active = if (resuming) outcome == 5 && previousIndex == index && attempts == quizTriesLeft && attempts in 1..3
            else when (outcome) {
                0 -> previousIndex == null && index == 0 && attempts == 3
                1 -> previousIndex != null && index == previousIndex + 1 && attempts == quizTriesLeft
                2 -> index == previousIndex && attempts == quizTriesLeft - 1 && attempts > 0
                else -> false
            }
            val terminal = when (outcome) {
                3 -> index == previousIndex && quizTriesLeft == 1 && attempts == 0
                4 -> index == 23 && previousIndex == 23 && attempts == quizTriesLeft
                else -> false
            }
            if (active) {
                val initials = mutableSetOf<Char>()
                for (position in 6..10) {
                    val option = readIndex(bytes, position)
                    if (option !in dictionary.indices || !initials.add(dictionary[option].first())) {
                        throw VaultFailure(VaultFailureCode.NATIVE)
                    }
                }
                bytes.copyInto(quizOptions, startIndex = 12)
                quizIndex = index
                phase = Phase.CONFIRMING
            } else if (terminal) {
                if ((12..21).any { bytes[it] != 0.toByte() }) throw VaultFailure(VaultFailureCode.NATIVE)
                quizOptions.fill(0)
                quizIndex = null
                quizComplete = outcome == 4
                phase = if (quizComplete) Phase.CONFIRMING else Phase.EXHAUSTED
            } else {
                throw VaultFailure(VaultFailureCode.NATIVE)
            }
            quizWrong = outcome == 2
            quizTriesLeft = attempts
            quizGeneration = generation
        } finally {
            bytes.fill(0)
        }
    }

    val quizVerified: Boolean
        get() = phase == Phase.CONFIRMING && quizComplete

    fun returnToCompletedRestore() {
        requireLive()
        if (mode != Mode.RESTORE || phase != Phase.READY_TO_PROTECT) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        readWords()
        releaseValidatedRestoreDraft()
    }

    fun commit(
        acceptConfirmed: (ByteArray, ByteArray) -> Boolean,
        acceptRestored: (ByteArray) -> Boolean,
    ): Boolean {
        requireLive()
        val restored = phase == Phase.READY_TO_PROTECT
        if (!restored && !quizVerified) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        phase = Phase.COMMITTING
        workDeadline = now() + WORK_BUDGET_MILLIS
        // The coordinator synchronously copies these buffers on acceptance.
        // A rejected admission leaves exact draft cleanup with this owner.
        val accepted = try {
            if (restored) acceptRestored(current)
            else acceptConfirmed(current, byteArrayOf())
        } catch (failure: Exception) {
            close()
            throw failure
        }
        if (accepted) {
            token?.fill(0)
            token = null
            eraseBuffers()
        } else close()
        return accepted
    }

    override fun close() {
        if (phase == Phase.CLOSED) {
            if (cleanupFailed) throw VaultFailure(VaultFailureCode.STORAGE)
            return
        }
        phase = Phase.CLOSED
        val current = token
        token = null
        var released = true
        try {
            if (current != null) {
                released = runCatching { native.abort(current).let { it == 0 || it == 5 } }.getOrDefault(false)
                if (!released) released = runCatching { native.reset() }.getOrDefault(false)
            }
        } finally {
            current?.fill(0)
            eraseBuffers()
        }
        if (!released) { cleanupFailed = true; throw VaultFailure(VaultFailureCode.STORAGE) }
    }

    private fun requireInput() {
        requireLive()
        if (phase != Phase.ENTERING) throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    private fun releaseValidatedRestoreDraft() {
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        val status = runCatching { native.abort(current) }.getOrElse {
            current.fill(0)
            token = null
            cleanupFailed = true
            phase = Phase.CLOSED
            eraseBuffers()
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        current.fill(0)
        token = null
        if (status != 0 && status != 5) {
            cleanupFailed = true
            phase = Phase.CLOSED
            eraseBuffers()
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        phase = Phase.ENTERING
    }

    private val canEnter: Boolean
        get() = phase == Phase.ENTERING && selectedCount < 24

    private fun readWords() {
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        val words = payload(native.words(current), 48)
        try {
            if ((0 until 24).any { readIndex(words, it) >= 2048 }) throw VaultFailure(VaultFailureCode.NATIVE)
            words.copyInto(indices)
            selectedCount = 24
        } finally { words.fill(0) }
    }

    private fun takeDraft(call: () -> ByteArray) {
        var received = false
        var nativeAccepted = false
        try {
            val packet = call()
            received = true
            nativeAccepted = packet.size >= 4 && ByteBuffer.wrap(packet).int == 0
            val candidate = payload(packet, 32)
            if (candidate.all { it == 0.toByte() }) { candidate.fill(0); throw VaultFailure(VaultFailureCode.NATIVE) }
            token = candidate
        } catch (failure: Exception) {
            // Failed native begin owns no draft. Only an ambiguous call or a
            // malformed success can require a generation-guarded owner reset.
            if ((!received || nativeAccepted) &&
                !runCatching { native.reset() }.getOrDefault(false)) {
                phase = Phase.CLOSED
                cleanupFailed = true
                eraseBuffers()
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            throw failure
        }
    }

    private fun erasePrefix() { prefix.fill('\u0000'); prefixLength = 0 }
    private fun eraseBuffers() {
        quizOptions.fill(0)
        quizGeneration = 0
        quizIndex = null
        quizTriesLeft = 3
        quizWrong = false
        quizComplete = false
        indices.fill(0)
        selectedCount = 0
        erasePrefix()
    }

    companion object {
        const val WORK_BUDGET_MILLIS = 300_000L
        private fun readIndex(bytes: ByteArray, position: Int): Int =
            ((bytes[position * 2].toInt() and 255) shl 8) or (bytes[position * 2 + 1].toInt() and 255)

        private fun payload(packet: ByteArray, exact: Int?, maximum: Int = 48): ByteArray {
            try {
                if (packet.size < 4 || packet.size > 4 + maximum) throw VaultFailure(VaultFailureCode.NATIVE)
                when (ByteBuffer.wrap(packet).int) {
                    0 -> Unit
                    1 -> throw VaultFailure(VaultFailureCode.CORRUPT)
                    4 -> throw VaultFailure(VaultFailureCode.BUSY)
                    5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
                    else -> throw VaultFailure(VaultFailureCode.NATIVE)
                }
                if (exact != null && packet.size != 4 + exact) throw VaultFailure(VaultFailureCode.NATIVE)
                return packet.copyOfRange(4, packet.size)
            } finally { packet.fill(0) }
        }
    }
}
