package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.time.YearMonth

internal interface RecoveryNative {
    fun dictionary(): ByteArray
    fun create(): ByteArray
    fun createDice(): ByteArray
    fun diceBaseWords(token: ByteArray): ByteArray
    fun diceAppend(token: ByteArray, face: Int): ByteArray
    fun diceUndo(token: ByteArray): ByteArray
    fun diceFinish(token: ByteArray): Int
    fun restore(indices: ByteArray): ByteArray
    fun words(token: ByteArray): ByteArray
    fun challenge(token: ByteArray): ByteArray
    fun checkConfirmation(token: ByteArray, answers: ByteArray): Long
    fun abort(token: ByteArray): Int
    fun reset(): Boolean
}

internal class DirectRecoveryNative(private val resetIfOwned: () -> Boolean) : RecoveryNative {
    override fun dictionary() = NativeBridge.vaultDictionary()
    override fun create() = NativeBridge.vaultCreate()
    override fun createDice() = NativeBridge.vaultCreateDice()
    override fun diceBaseWords(token: ByteArray) = NativeBridge.vaultDiceBaseWords(token)
    override fun diceAppend(token: ByteArray, face: Int) = NativeBridge.vaultDiceAppend(token, face)
    override fun diceUndo(token: ByteArray) = NativeBridge.vaultDiceUndo(token)
    override fun diceFinish(token: ByteArray) = NativeBridge.vaultDiceFinish(token)
    override fun restore(indices: ByteArray) = NativeBridge.vaultRestore(indices)
    override fun words(token: ByteArray) = NativeBridge.vaultWords(token)
    override fun challenge(token: ByteArray) = NativeBridge.vaultChallenge(token)
    override fun checkConfirmation(token: ByteArray, answers: ByteArray) = NativeBridge.vaultCheckConfirmation(token, answers)
    override fun abort(token: ByteArray) = NativeBridge.vaultAbort(token)
    override fun reset() = resetIfOwned()
}

/// Native-only secret state. There is no text-input connection, phrase String,
/// serialization, or getter for a complete phrase/answer buffer.
internal class AndroidRecoverySession(
    private val native: RecoveryNative,
    private val now: () -> Long,
    val mode: Mode,
    private val currentMonth: () -> YearMonth = YearMonth::now,
) : AutoCloseable {
    enum class Mode { CREATE, CREATE_DICE, RESTORE }
    enum class Phase {
        DICE_BASE, DICE_ENTRY, ENTERING, REVEALING, CONFIRMING,
        WALLET_START, RESTORE_REVIEW, READY_TO_PROTECT,
        EXHAUSTED, COMMITTING, CLOSED,
    }
    enum class DiceFinish { READY, TOO_FEW, BIASED }
    enum class BackupCheck { MATCHED, RETRY, EXHAUSTED }
    var confirmationMatched = false
        private set
    var confirmationMismatch = false
        private set

    val dictionary: List<String>
    var workDeadline: Long? = null
        private set
    var phase = when (mode) {
        Mode.CREATE -> Phase.REVEALING
        Mode.CREATE_DICE -> Phase.DICE_BASE
        Mode.RESTORE -> Phase.ENTERING
    }
        private set
    var selectedCount = 0
        private set
    var answerCount = 0
        private set
    var prefixLength = 0
        private set
    var editingPosition: Int? = null
        private set
    var diceCount = 0
        private set
    var diceRestartRequired = false
        private set
    var walletStartChoice: WalletStartChoice = WalletStartChoice.None
        private set

    private val indices = ByteArray(48)
    private val answers = ByteArray(6)
    private val prefix = CharArray(8)
    private var token: ByteArray? = null
    private var positions: ByteArray? = null
    private var cleanupFailed = false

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
        if (mode == Mode.CREATE || mode == Mode.CREATE_DICE) {
            try {
                if (mode == Mode.CREATE) {
                    takeDraft { native.create() }
                    readWords()
                } else {
                    takeDraft { native.createDice() }
                    readDiceBase()
                }
            } catch (failure: Exception) {
                val released = runCatching { close() }.isSuccess
                throw if (released) failure else VaultFailure(VaultFailureCode.STORAGE)
            }
        }
    }

    fun finishDiceBasePreview() {
        requireLive()
        if (mode != Mode.CREATE_DICE || phase != Phase.DICE_BASE || selectedCount != 24) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        indices.fill(0)
        selectedCount = 0
        phase = Phase.DICE_ENTRY
    }

    fun appendDice(face: Int): Boolean {
        requireDiceEntry()
        if (diceRestartRequired) return false
        if (face !in 1..6) throw VaultFailure(VaultFailureCode.CORRUPT)
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        val updated = diceMutation(native.diceAppend(current, face)) ?: return false
        if (updated != diceCount + 1 || updated !in 1..MAX_DICE_ROLLS) {
            throw VaultFailure(VaultFailureCode.NATIVE)
        }
        diceCount = updated
        return true
    }

    fun undoDice(): Boolean {
        requireDiceEntry()
        if (diceRestartRequired) return false
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        val updated = diceMutation(native.diceUndo(current))
            ?: throw VaultFailure(VaultFailureCode.NATIVE)
        if (updated != maxOf(0, diceCount - 1)) throw VaultFailure(VaultFailureCode.NATIVE)
        diceCount = updated
        return updated >= 0
    }

    fun finishDice(): DiceFinish {
        requireDiceEntry()
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        return when (native.diceFinish(current)) {
            0 -> {
                readWords()
                diceCount = 0
                phase = Phase.REVEALING
                DiceFinish.READY
            }
            17 -> DiceFinish.TOO_FEW
            18 -> {
                if (diceCount == MAX_DICE_ROLLS) diceRestartRequired = true
                DiceFinish.BIASED
            }
            5 -> { close(); throw VaultFailure(VaultFailureCode.EXPIRED) }
            13 -> throw VaultFailure(VaultFailureCode.RESOURCE_LIMIT)
            else -> throw VaultFailure(VaultFailureCode.NATIVE)
        }
    }

    fun requireLive() {
        if (phase == Phase.CLOSED) throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    fun type(letter: Char) {
        requireInput()
        if ((phase == Phase.ENTERING && selectedCount == 24 && editingPosition == null) ||
            (phase == Phase.CONFIRMING && answerCount == 3)) return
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
        else if (phase == Phase.ENTERING && editingPosition != null) {
            // The existing word remains intact until a replacement candidate is
            // selected. An empty-prefix delete must not shorten the phrase.
        } else if (phase == Phase.ENTERING && selectedCount > 0) {
            selectedCount--
            indices[selectedCount * 2] = 0
            indices[selectedCount * 2 + 1] = 0
        } else if (phase == Phase.CONFIRMING && answerCount > 0) {
            confirmationMatched = false
            answerCount--
            answers[answerCount * 2] = 0
            answers[answerCount * 2 + 1] = 0
        }
    }

    fun candidates(): List<Int> {
        requireInput()
        if (prefixLength == 0) return emptyList()
        if ((phase == Phase.ENTERING && selectedCount == 24 && editingPosition == null) ||
            (phase == Phase.CONFIRMING && answerCount == 3)) return emptyList()
        return dictionary.indices.asSequence().filter { index ->
            val word = dictionary[index]
            word.length >= prefixLength && (0 until prefixLength).all { word[it] == prefix[it] }
        }.take(6).toList()
    }

    fun select(index: Int) {
        requireInput()
        if (index !in candidates()) throw VaultFailure(VaultFailureCode.CORRUPT)
        val target: ByteArray
        val offset: Int
        if (phase == Phase.ENTERING) {
            val replacement = editingPosition
            if (selectedCount >= 24 && replacement == null) throw VaultFailure(VaultFailureCode.CORRUPT)
            target = indices
            offset = if (replacement != null) replacement * 2 else selectedCount++ * 2
            editingPosition = null
        } else {
            if (answerCount >= 3) throw VaultFailure(VaultFailureCode.CORRUPT)
            target = answers
            offset = answerCount++ * 2
        }
        target[offset] = (index ushr 8).toByte()
        target[offset + 1] = index.toByte()
        erasePrefix()
    }

    // The native painter resolves one public dictionary entry at a time. It
    // never receives the phrase, entropy or a joined recovery string.
    fun wordIndex(position: Int): Int? {
        requireLive()
        if (phase !in setOf(Phase.DICE_BASE, Phase.ENTERING, Phase.REVEALING, Phase.RESTORE_REVIEW) ||
            position !in 0 until selectedCount) return null
        return readIndex(indices, position)
    }

    fun drawPrefix(draw: (CharArray, Int) -> Unit) {
        requireInput()
        draw(prefix, prefixLength)
    }

    fun inputPosition(): Int? {
        requireInput()
        return when (phase) {
            Phase.ENTERING -> editingPosition ?: selectedCount.takeIf { it < 24 }
            Phase.CONFIRMING -> confirmationPosition()
            else -> null
        }
    }

    val readyForConfirmation: Boolean
        get() = phase == Phase.ENTERING && selectedCount == 24 &&
            editingPosition == null && prefixLength == 0

    fun beginEdit(position: Int) {
        requireLive()
        if (position !in 0 until 24) throw VaultFailure(VaultFailureCode.CORRUPT)
        if (mode != Mode.RESTORE || phase !in setOf(Phase.ENTERING, Phase.RESTORE_REVIEW) ||
            position >= selectedCount) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        if (phase == Phase.RESTORE_REVIEW) abortValidatedDraftForEdit()
        erasePrefix()
        editingPosition = position
    }

    fun cancelEdit() {
        requireLive()
        if (mode != Mode.RESTORE || phase != Phase.ENTERING || editingPosition == null) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        erasePrefix()
        editingPosition = null
    }

    fun beginConfirmation() {
        requireLive()
        if (phase == Phase.ENTERING) {
            if (!readyForConfirmation) throw VaultFailure(VaultFailureCode.CORRUPT)
            // On invalid checksum Rust creates no draft. Keep the entered words
            // available for correction until the user cancels or leaves.
            takeDraft { native.restore(indices) }
            indices.fill(0)
            answers.fill(0)
            selectedCount = 0
            answerCount = 0
            editingPosition = null
            erasePrefix()
            walletStartChoice = WalletStartChoice.None
            phase = Phase.WALLET_START
            return
        } else if (phase != Phase.REVEALING) throw VaultFailure(VaultFailureCode.CANCELLED)
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (positions == null) readChallenge(current)
            indices.fill(0)
            answers.fill(0)
            selectedCount = 0
            answerCount = 0
            editingPosition = null
            erasePrefix()
            phase = Phase.CONFIRMING
        } catch (failure: Exception) {
            val released = runCatching { close() }.isSuccess
            throw if (released) failure else VaultFailure(VaultFailureCode.STORAGE)
        }
    }

    private fun readChallenge(current: ByteArray) {
        val challenge = payload(native.challenge(current), 3)
        if (challenge.any { it.toInt() !in 0..23 } || challenge.toSet().size != 3) {
            challenge.fill(0)
            throw VaultFailure(VaultFailureCode.NATIVE)
        }
        positions?.fill(0)
        positions = challenge
    }

    fun confirmationPosition(): Int? {
        requireLive()
        return if (phase == Phase.CONFIRMING && answerCount < 3) positions?.get(answerCount)?.toInt() else null
    }

    // Native canvas reads one slot at draw time; no answer-buffer snapshot or text DTO.
    fun confirmationSlotPosition(slot: Int): Int? {
        requireLive()
        return if (phase == Phase.CONFIRMING && slot in 0..2) positions?.get(slot)?.toInt() else null
    }

    fun confirmationAnswerIndex(slot: Int): Int? {
        requireLive()
        return if (phase == Phase.CONFIRMING && slot in 0 until answerCount) readIndex(answers, slot) else null
    }

    fun checkConfirmation(): BackupCheck {
        requireLive()
        if (phase != Phase.CONFIRMING || answerCount != 3) throw VaultFailure(VaultFailureCode.CORRUPT)
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        val result = native.checkConfirmation(current, answers)
        val status = (result ushr 32).toInt()
        val remaining = result and 0xffffffffL
        return when (status) {
            0 -> {
                if (remaining !in 0L..2L) throw VaultFailure(VaultFailureCode.NATIVE)
                confirmationMatched = true
                confirmationMismatch = false
                BackupCheck.MATCHED
            }
            24 -> {
                if (remaining !in 1L..2L) throw VaultFailure(VaultFailureCode.NATIVE)
                confirmationMatched = false
                confirmationMismatch = true
                answers.fill(0)
                answerCount = 0
                erasePrefix()
                try { readChallenge(current) } catch (failure: Exception) {
                    val released = runCatching { close() }.isSuccess
                    throw if (released) failure else VaultFailure(VaultFailureCode.STORAGE)
                }
                BackupCheck.RETRY
            }
            25 -> {
                if (remaining != 0L) throw VaultFailure(VaultFailureCode.NATIVE)
                // Rust has already erased/dropped this exact draft. Keep no token
                // for a generic reset that could touch a later replacement.
                current.fill(0)
                token = null
                eraseBuffers()
                phase = Phase.EXHAUSTED
                BackupCheck.EXHAUSTED
            }
            5 -> throw VaultFailure(VaultFailureCode.EXPIRED)
            else -> throw VaultFailure(VaultFailureCode.NATIVE)
        }
    }

    fun createNewWalletAfterExhaustion() {
        requireLive()
        if (phase != Phase.EXHAUSTED || token != null || cleanupFailed || mode == Mode.RESTORE) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        // Only authoritative exhaustion reaches this state. Keep the original
        // empty-wallet admission and presentation owner; no Save was admitted.
        eraseBuffers()
        workDeadline = null
        try {
            if (mode == Mode.CREATE) {
                takeDraft { native.create() }
                readWords()
                phase = Phase.REVEALING
            } else {
                takeDraft { native.createDice() }
                readDiceBase()
                phase = Phase.DICE_BASE
            }
        } catch (failure: Exception) {
            val released = runCatching { close() }.isSuccess
            throw if (released) failure else VaultFailure(VaultFailureCode.STORAGE)
        }
    }

    fun showWordsAgain() {
        requireLive()
        if (phase != Phase.CONFIRMING) throw VaultFailure(VaultFailureCode.CANCELLED)
        try { readWords() }
        catch (failure: Exception) { close(); throw failure }
        answers.fill(0)
        answerCount = 0
        confirmationMatched = false
        confirmationMismatch = false
        erasePrefix()
        phase = Phase.REVEALING
    }

    fun selectWalletStartNone() {
        requireWalletStart()
        walletStartChoice = WalletStartChoice.None
    }

    fun latestWalletStartMonth(): YearMonth {
        requireWalletStart()
        return currentMonth()
    }

    fun selectWalletStartMonth(value: Int) {
        requireWalletStart()
        val year = value / 100
        val month = value % 100
        val candidate = runCatching { YearMonth.of(year, month) }.getOrNull()
            ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        if (candidate < MIN_WALLET_START_MONTH || candidate > currentMonth()) {
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
        walletStartChoice = WalletStartChoice.Month(value)
    }

    fun selectWalletStartHeight(value: String) {
        requireWalletStart()
        if (value.isEmpty() || value.length > 10 || value.any { it !in '0'..'9' }) {
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
        val height = value.toLongOrNull()
        if (height == null || height !in WalletStartChoice.SAPLING_ACTIVATION_HEIGHT..WalletStartChoice.MAX_HEIGHT) {
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
        walletStartChoice = WalletStartChoice.Height(height)
    }

    fun confirmWalletStart() {
        requireWalletStart()
        val selected = walletStartChoice
        if (selected is WalletStartChoice.Month) {
            val value = selected.value.toInt()
            val candidate = runCatching { YearMonth.of(value / 100, value % 100) }.getOrNull()
            if (candidate == null || candidate < MIN_WALLET_START_MONTH || candidate > currentMonth()) {
                throw VaultFailure(VaultFailureCode.INVALID_INPUT)
            }
        }
        phase = Phase.READY_TO_PROTECT
    }

    fun returnToWalletStart() {
        requireLive()
        if (mode != Mode.RESTORE || phase != Phase.READY_TO_PROTECT) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        phase = Phase.WALLET_START
    }

    fun showRestoreReview() {
        requireWalletStart()
        readWords()
        editingPosition = null
        erasePrefix()
        phase = Phase.RESTORE_REVIEW
    }

    fun resumeWalletStart() {
        requireLive()
        if (mode != Mode.RESTORE || phase != Phase.RESTORE_REVIEW) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        indices.fill(0)
        selectedCount = 0
        editingPosition = null
        erasePrefix()
        phase = Phase.WALLET_START
    }

    fun commit(
        acceptConfirmed: (ByteArray, ByteArray) -> Boolean,
        acceptRestored: (ByteArray, WalletStartChoice) -> Boolean,
    ): Boolean {
        requireLive()
        val restored = phase == Phase.READY_TO_PROTECT
        if (!restored && (phase != Phase.CONFIRMING || answerCount != 3 || !confirmationMatched)) {
            throw VaultFailure(VaultFailureCode.CORRUPT)
        }
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        phase = Phase.COMMITTING
        workDeadline = now() + WORK_BUDGET_MILLIS
        // The coordinator synchronously copies these buffers on acceptance.
        // A rejected admission leaves exact draft cleanup with this owner.
        val accepted = try {
            if (restored) acceptRestored(current, walletStartChoice) else acceptConfirmed(current, answers)
        }
            catch (failure: Exception) { close(); throw failure }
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
        if (phase != Phase.ENTERING && phase != Phase.CONFIRMING) throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    private fun requireWalletStart() {
        requireLive()
        if (mode != Mode.RESTORE || phase != Phase.WALLET_START) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
    }

    private fun abortValidatedDraftForEdit() {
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
        walletStartChoice = WalletStartChoice.None
        phase = Phase.ENTERING
    }

    private val canEnter: Boolean
        get() = if (phase == Phase.ENTERING) {
            editingPosition != null || selectedCount < 24
        } else answerCount < 3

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
        confirmationMatched = false
        confirmationMismatch = false
        indices.fill(0)
        answers.fill(0)
        positions?.fill(0)
        positions = null
        selectedCount = 0
        answerCount = 0
        editingPosition = null
        diceCount = 0
        diceRestartRequired = false
        walletStartChoice = WalletStartChoice.None
        erasePrefix()
    }

    private fun requireDiceEntry() {
        requireLive()
        if (mode != Mode.CREATE_DICE || phase != Phase.DICE_ENTRY) {
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
    }

    private fun readDiceBase() {
        val current = token ?: throw VaultFailure(VaultFailureCode.NATIVE)
        val words = payload(native.diceBaseWords(current), 48)
        try {
            if ((0 until 24).any { readIndex(words, it) >= 2048 }) throw VaultFailure(VaultFailureCode.NATIVE)
            words.copyInto(indices)
            selectedCount = 24
        } finally { words.fill(0) }
    }

    private fun diceMutation(packet: ByteArray): Int? {
        try {
            if (packet.size < 4 || packet.size > 6) throw VaultFailure(VaultFailureCode.NATIVE)
            return when (ByteBuffer.wrap(packet).int) {
                0 -> {
                    if (packet.size != 6) throw VaultFailure(VaultFailureCode.NATIVE)
                    ((packet[4].toInt() and 255) shl 8) or (packet[5].toInt() and 255)
                }
                5 -> { close(); throw VaultFailure(VaultFailureCode.EXPIRED) }
                13 -> {
                    if (packet.size != 4) throw VaultFailure(VaultFailureCode.NATIVE)
                    null
                }
                else -> throw VaultFailure(VaultFailureCode.NATIVE)
            }
        } finally { packet.fill(0) }
    }

    companion object {
        const val WORK_BUDGET_MILLIS = 300_000L
        const val MIN_DICE_ROLLS = 50
        const val MAX_DICE_ROLLS = 256
        val MIN_WALLET_START_MONTH: YearMonth = YearMonth.of(2018, 10)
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
