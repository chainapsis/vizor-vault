package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.time.YearMonth
import org.junit.Assert.*
import org.junit.Test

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
    var wordValue = 0
    var abortStatus = 0
    var resetSucceeds = true
    var inputReference: ByteArray? = null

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
        if (restoreStatus != 0) return packet(byteArrayOf(), restoreStatus)
        owned = true
        return packet(ByteArray(tokenBytes) { 9 })
    }
    override fun words(token: ByteArray): ByteArray {
        tokenReferences.add(token)
        return packet(ByteBuffer.allocate(48).apply { repeat(24) { putShort(wordValue.toShort()) } }.array())
    }
    var quizIndex = 0
    var quizGeneration = 0L
    var remaining = 3
    var quizChoices = 0
    var invalidQuizOptions = false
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

    private fun quizPacket(outcome: Int): ByteArray = packet(ByteBuffer.allocate(22).apply {
        put(1.toByte()).put(outcome.toByte()).put(quizIndex.toByte()).put(remaining.toByte())
        putLong(++quizGeneration)
        repeat(5) { option ->
            val word = when {
                outcome >= 3 || invalidQuizOptions -> 0
                option == 0 -> wordValue
                else -> option * 384 + (3 - remaining)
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

class RecoverySessionTest {
    private class Fixture(mode: AndroidRecoverySession.Mode) {
        val native = SyntheticRecoveryNative()
        var clock = 100L
        var month: YearMonth = YearMonth.of(2026, 11)
        val session = AndroidRecoverySession(native, { clock }, mode) { month }
        fun choose(index: Int) {
            native.dictionaryWords[index].forEach { session.type(it) }
            assertTrue(index in session.candidates())
            session.select(index)
        }
        fun enterPhrase() { repeat(24) { choose(it) } }
        fun answer(option: Int) = session.chooseQuiz(session.quizGeneration, option)
        fun exhaust() { session.startQuiz(); repeat(3) { answer(1) } }
        fun complete() { session.startQuiz(); repeat(24) { answer(0) } }
    }

    @Test fun quizRequiresAllTwentyFourWordsBeforeSaveAndLeavesWorkDeadlineUnset() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.startQuiz()
        assertNull(f.session.workDeadline)
        val first = f.session.quizGeneration
        val options = (0..4).map(f.session::quizOption)
        f.answer(1)
        assertEquals(0, f.session.quizIndex)
        assertTrue(f.session.quizWrong)
        assertEquals(2, f.session.quizTriesLeft)
        assertEquals(emptySet<String?>(), options.drop(1).toSet().intersect((1..4).map(f.session::quizOption).toSet()))
        f.session.chooseQuiz(first, 0)
        assertEquals(1, f.native.quizChoices)
        repeat(23) { f.answer(0) }
        assertCode(VaultFailureCode.CORRUPT) { f.session.commit({ _, _ -> fail(); false }, { _, _ -> fail(); false }) }
        assertEquals(23, f.session.quizIndex)
        assertNull(f.session.workDeadline)
        f.answer(0)
        assertTrue(f.session.quizVerified)
        assertEquals(2, f.session.quizTriesLeft)
        assertEquals(1, f.native.creates)
        f.session.close()
    }


    @Test fun exhaustedQuizKeepsExactDraftUntilExplicitClose() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.exhaust()
        assertEquals(AndroidRecoverySession.Phase.EXHAUSTED, f.session.phase)
        assertTrue(f.native.owned)
        assertEquals(0, f.native.aborts)
        assertCode(VaultFailureCode.CORRUPT) { f.session.commit({ _, _ -> fail(); false }, { _, _ -> fail(); false }) }
        f.session.close()
        f.session.close()
        assertEquals(1, f.native.aborts)
        assertEquals(0, f.native.resets)
        assertTrue(f.native.tokenReferences.all { token -> token.all { it == 0.toByte() } })
    }


    @Test fun exhaustedCreationReturnsToTheSameWordsThenStartsAtWordOne() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        val original = (0..23).map(f.session::wordIndex)
        f.exhaust()
        val previousGeneration = f.session.quizGeneration
        f.session.returnToQuizWords()
        assertEquals(original, (0..23).map(f.session::wordIndex))
        assertEquals(AndroidRecoverySession.Phase.REVEALING, f.session.phase)
        assertEquals(1, f.native.creates)
        assertEquals(0, f.native.aborts)
        f.session.startQuiz()
        assertEquals(0, f.session.quizIndex)
        assertEquals(3, f.session.quizTriesLeft)
        assertTrue(f.session.quizGeneration > previousGeneration)
        assertFalse(f.session.quizVerified)
        f.session.close()
    }


    @Test fun returningToTheWordsRequiresAnExhaustedCreation() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertCode(VaultFailureCode.CORRUPT) { f.session.returnToQuizWords() }
        f.session.startQuiz()
        f.answer(1)
        assertCode(VaultFailureCode.CORRUPT) { f.session.returnToQuizWords() }
        f.session.close()
        assertCode(VaultFailureCode.CANCELLED) { f.session.returnToQuizWords() }
        val restored = Fixture(AndroidRecoverySession.Mode.RESTORE)
        assertCode(VaultFailureCode.CORRUPT) { restored.session.returnToQuizWords() }
        assertEquals(0, restored.native.creates)
        restored.session.close()
    }


    @Test fun failedQuizReturnDoesNotStartAReplacementDraft() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.exhaust()
        f.native.returnQuizStatus = 6
        assertCode(VaultFailureCode.NATIVE) { f.session.returnToQuizWords() }
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(1, f.native.creates)
        assertEquals(0, f.native.resets)
        f.session.close()
        assertEquals(1, f.native.aborts)
    }


    @Test fun failedReturnToWordsRetiresItsDraft() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.exhaust()
        f.native.wordValue = 2048
        assertCode(VaultFailureCode.NATIVE) { f.session.returnToQuizWords() }
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(1, f.native.aborts)
        assertEquals(0, f.native.resets)
        assertFalse(f.native.owned)
        assertTrue(f.native.tokenReferences.all { token -> token.all { it == 0.toByte() } })
        assertNull(f.session.workDeadline)
    }


    @Test fun uncertainQuizReturnCleanupBlocksFurtherCreation() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.exhaust()
        f.native.wordValue = 2048
        f.native.abortStatus = 6
        f.native.resetSucceeds = false
        assertCode(VaultFailureCode.STORAGE) { f.session.returnToQuizWords() }
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertCode(VaultFailureCode.STORAGE) { f.session.close() }
        assertEquals(1, f.native.resets)
        assertCode(VaultFailureCode.CANCELLED) { f.session.returnToQuizWords() }
        assertEquals(1, f.native.creates)
    }


    @Test fun quizExposesFiveCurrentOptionsAndNotThePhrase() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertNull(f.session.quizOption(0))
        f.session.startQuiz()
        assertEquals(0, f.session.quizIndex)
        assertEquals(5, (0..4).map { f.session.quizOption(it)!!.first() }.toSet().size)
        assertNull(f.session.quizOption(-1))
        assertNull(f.session.quizOption(5))
        assertNull(f.session.wordIndex(0))
        f.answer(0)
        assertEquals(1, f.session.quizIndex)
        f.session.close()
        assertNull(f.session.quizOption(0))
    }


    @Test fun creationKeepsExactDraftAndErasesEveryNativePacket() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertEquals(24, f.session.selectedCount)
        f.exhaust()
        f.clock += 150_000
        f.session.returnToQuizWords()
        f.session.startQuiz()
        assertEquals(1, f.native.creates)
        assertEquals(2, f.native.challenges)
        assertEquals(0, f.session.selectedCount)
        assertTrue(f.native.tokenReferences.all { it === f.native.tokenReferences.first() })
        f.session.close()
        assertEquals(1, f.native.aborts)
        assertTrue(f.native.tokenReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertTrue(f.native.packets.all { bytes -> bytes.all { it == 0.toByte() } })
    }


    @Test fun editingNeverCreatesAProtectedWorkDeadline() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertNull(f.session.workDeadline)
        f.clock += 901_000
        f.session.requireLive()
        assertNull(f.session.workDeadline)
        f.session.close()
    }

    @Test fun restoreUsesExactIndicesThenClearsPhraseWithoutBackupChallenge() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.enterPhrase()
        assertEquals(23, f.session.wordIndex(23))
        f.session.beginConfirmation()
        assertEquals(1, f.native.restores)
        assertTrue(f.native.inputReference!!.all { it == 0.toByte() })
        assertNull(f.session.wordIndex(0))
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)
        assertEquals(0, f.native.challenges)
        assertEquals(WalletStartChoice.None, f.session.walletStartChoice)
        f.session.confirmWalletStart()
        assertEquals(AndroidRecoverySession.Phase.READY_TO_PROTECT, f.session.phase)
        var restored = false
        assertTrue(f.session.commit({ _, _ -> fail("Restore must not use confirmation answers"); false }, { _, choice ->
            assertEquals(WalletStartChoice.None, choice)
            restored = true
            true
        }))
        assertTrue(restored)
        assertEquals(AndroidRecoverySession.Phase.COMMITTING, f.session.phase)
        f.session.close()
    }

    @Test fun restoreTypingAndDraftCreationHaveNoInputDeadline() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.clock += 901_000
        f.session.replacePrefix("a")
        f.session.select(0)
        f.clock += 901_000
        f.session.beginEdit(0)
        f.session.cancelEdit()
        repeat(22) { f.choose(it + 1) }
        f.choose(23)
        f.session.beginConfirmation()
        assertNull(f.session.workDeadline)
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)
        f.session.close()
    }

    @Test fun restoreChoiceKeepsOneDraftAcrossReviewAndPinBackAndRevalidatesNativeMonth() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.enterPhrase()
        f.session.beginConfirmation()
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)

        f.session.selectWalletStartMonth(202610)
        assertEquals(WalletStartChoice.Month(202610), f.session.walletStartChoice)
        f.month = YearMonth.of(2026, 9)
        assertCode(VaultFailureCode.INVALID_INPUT) { f.session.confirmWalletStart() }
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)
        f.session.showRestoreReview()
        assertEquals(AndroidRecoverySession.Phase.RESTORE_REVIEW, f.session.phase)
        assertEquals(24, f.session.selectedCount)
        f.session.resumeWalletStart()
        f.session.selectWalletStartHeight("4294967295")
        f.session.confirmWalletStart()
        assertEquals(AndroidRecoverySession.Phase.READY_TO_PROTECT, f.session.phase)

        f.session.returnToWalletStart()
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)
        assertEquals(WalletStartChoice.Height(4_294_967_295L), f.session.walletStartChoice)
        f.session.showRestoreReview()
        assertEquals(AndroidRecoverySession.Phase.RESTORE_REVIEW, f.session.phase)
        assertEquals(1, f.native.restores)
        assertEquals(0, f.native.aborts)
        assertEquals(24, f.session.selectedCount)
        f.session.resumeWalletStart()
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)
        assertEquals(1, f.native.restores)
        assertEquals(0, f.native.aborts)
        f.session.close()
    }

    @Test fun restoreChoiceRejectsNonAsciiHeightAliasesAndResetsOnlyAfterExactDraftEdit() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.enterPhrase()
        f.session.beginConfirmation()
        listOf("", "0", "419199", "+419200", "４１９２００", "4294967296", "12345678901").forEach {
            assertCode(VaultFailureCode.INVALID_INPUT) { f.session.selectWalletStartHeight(it) }
        }
        f.session.selectWalletStartMonth(201810)
        f.session.showRestoreReview()
        f.session.beginEdit(7)
        assertEquals(AndroidRecoverySession.Phase.ENTERING, f.session.phase)
        assertEquals(WalletStartChoice.None, f.session.walletStartChoice)
        assertEquals(1, f.native.aborts)
        assertEquals(0, f.native.resets)
        f.choose(42)
        f.session.beginConfirmation()
        assertEquals(2, f.native.restores)
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)
        f.session.close()
    }

    @Test fun checksumRejectionAllowsCorrectionWithoutCreatingReplacementDraft() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.enterPhrase()
        f.native.restoreStatus = 1
        assertCode(VaultFailureCode.CORRUPT) { f.session.beginConfirmation() }
        assertEquals(AndroidRecoverySession.Phase.ENTERING, f.session.phase)
        assertEquals(24, f.session.selectedCount)
        assertEquals(23, f.session.wordIndex(23))
        assertFalse(f.native.owned)
        assertEquals(0, f.native.resets)
        f.session.beginEdit(3)
        f.choose(24)
        assertEquals(0, f.session.wordIndex(0))
        assertEquals(2, f.session.wordIndex(2))
        assertEquals(24, f.session.wordIndex(3))
        assertEquals(4, f.session.wordIndex(4))
        assertEquals(23, f.session.wordIndex(23))
        f.native.restoreStatus = 0
        f.session.beginConfirmation()
        assertEquals(2, f.native.restores)
        f.session.close()
    }

    @Test fun editingOnePositionKeepsTheOtherTwentyThreeWordsAndCount() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.enterPhrase()
        f.session.beginEdit(12)
        assertEquals(12, f.session.editingPosition)
        assertEquals(12, f.session.inputPosition())
        assertCode(VaultFailureCode.CORRUPT) { f.session.beginConfirmation() }
        assertEquals(AndroidRecoverySession.Phase.ENTERING, f.session.phase)
        f.session.eraseLast()
        assertEquals(24, f.session.selectedCount)
        assertEquals(12, f.session.wordIndex(12))
        f.choose(100)
        assertNull(f.session.editingPosition)
        assertEquals(24, f.session.selectedCount)
        for (position in 0 until 24) {
            assertEquals(if (position == 12) 100 else position, f.session.wordIndex(position))
        }
        f.session.beginEdit(12)
        f.session.type('a')
        f.session.cancelEdit()
        assertEquals(100, f.session.wordIndex(12))
        assertEquals(0, f.session.prefixLength)
        f.session.close()
    }

    @Test fun editRejectsInvalidIndexIncompleteEntryAndPostConfirmationReuse() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        assertCode(VaultFailureCode.CORRUPT) { f.session.beginEdit(-1) }
        assertCode(VaultFailureCode.CORRUPT) { f.session.beginEdit(24) }
        assertCode(VaultFailureCode.CANCELLED) { f.session.beginEdit(0) }
        f.enterPhrase()
        f.session.beginConfirmation()
        assertEquals(AndroidRecoverySession.Phase.WALLET_START, f.session.phase)
        assertCode(VaultFailureCode.CANCELLED) { f.session.beginEdit(0) }
        assertNull(f.session.wordIndex(0))
        f.session.confirmWalletStart()
        assertEquals(AndroidRecoverySession.Phase.READY_TO_PROTECT, f.session.phase)
        assertCode(VaultFailureCode.CANCELLED) { f.session.beginEdit(0) }
        assertNull(f.session.wordIndex(0))
        f.session.returnToWalletStart()
        f.session.showRestoreReview()
        assertEquals(AndroidRecoverySession.Phase.RESTORE_REVIEW, f.session.phase)
        f.session.beginEdit(0)
        assertEquals(AndroidRecoverySession.Phase.ENTERING, f.session.phase)
        assertEquals(1, f.native.aborts)
        assertEquals(0, f.native.resets)
        assertEquals(0, f.session.wordIndex(0))
        f.session.close()
    }

    @Test fun completedQuizRejectsEditingAndCannotReopenTheWords() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.complete()
        assertCode(VaultFailureCode.CANCELLED) { f.session.beginEdit(0) }
        assertCode(VaultFailureCode.CORRUPT) { f.session.returnToQuizWords() }
        assertTrue(f.session.quizVerified)
        assertNull(f.session.quizOption(0))
        f.session.close()
    }


    @Test fun cancellationWhileEditingClearsPhrasePrefixAndEditState() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.enterPhrase()
        f.session.beginEdit(5)
        f.session.type('a')
        assertEquals(1, f.session.prefixLength)
        f.session.close()
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(0, f.session.selectedCount)
        assertEquals(0, f.session.prefixLength)
        assertNull(f.session.editingPosition)
        assertEquals(0, f.native.restores)
        assertCode(VaultFailureCode.CANCELLED) { f.session.wordIndex(5) }
    }

    @Test fun accessibilityFocusRequiresALiveVisibleForegroundRestoreSurface() {
        fun allowed(closed: Boolean = false, phase: AndroidRecoverySession.Phase = AndroidRecoverySession.Phase.ENTERING,
                    attached: Boolean = true, visible: Boolean = true, focused: Boolean = true,
                    targetAttached: Boolean = true, targetShown: Boolean = true) =
            NativeRecoveryAccessibility.canMoveFocus(closed, phase, AndroidRecoverySession.Phase.ENTERING,
                attached, visible, focused,
                targetAttached, targetShown)

        assertTrue(allowed())
        assertFalse(allowed(closed = true))
        assertFalse(allowed(phase = AndroidRecoverySession.Phase.CONFIRMING))
        assertFalse(allowed(attached = false))
        assertFalse(allowed(visible = false))
        assertFalse(allowed(focused = false))
        assertFalse(allowed(targetAttached = false))
        assertFalse(allowed(targetShown = false))
        assertFalse(NativeRecoveryAccessibility.canMoveFocus(false,
            AndroidRecoverySession.Phase.REVEALING, AndroidRecoverySession.Phase.ENTERING,
            true, true, true, true, true))
        assertTrue(NativeRecoveryAccessibility.canMoveFocus(false,
            AndroidRecoverySession.Phase.REVEALING, AndroidRecoverySession.Phase.REVEALING,
            true, true, true, true, true))
    }

    @Test fun explicitCloseAfterLongRevealErasesTheDraft() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertEquals(AndroidRecoverySession.Phase.REVEALING, f.session.phase)
        f.clock += 901_000
        f.session.requireLive()
        f.session.close()
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(1, f.native.aborts)
        assertFalse(f.native.owned)
    }

    @Test fun inputIsBoundedAndCandidateSelectionIsRequired() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        assertTrue(f.session.candidates().isEmpty())
        f.session.type('한')
        assertEquals(0, f.session.prefixLength)
        repeat(12) { f.session.type('a') }
        assertEquals(8, f.session.prefixLength)
        assertCode(VaultFailureCode.CORRUPT) { f.session.select(2047) }
        repeat(8) { f.session.eraseLast() }
        f.session.type('a')
        assertEquals(6, f.session.candidates().size)
        f.session.eraseLast()
        f.choose(12)
        f.session.eraseLast()
        assertEquals(0, f.session.selectedCount)
        assertNull(f.session.wordIndex(0))
        f.session.close()
    }

    @Test fun acceptedCommitTransfersOnceAndErasesOnlyModelOwnedBuffers() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.complete()
        var borrowedToken: ByteArray? = null
        var borrowedAnswers: ByteArray? = null
        var coordinatorCopy: ByteArray? = null
        f.clock += 901_000
        val expectedWorkDeadline = f.clock + 300_000
        assertTrue(f.session.commit({ token, answers ->
            assertEquals(expectedWorkDeadline, f.session.workDeadline)
            borrowedToken = token
            borrowedAnswers = answers
            coordinatorCopy = answers.copyOf()
            true
        }, { _, _ -> fail("Creation must use confirmed answers"); false }))
        assertTrue(borrowedToken!!.all { it == 0.toByte() })
        assertTrue(borrowedAnswers!!.all { it == 0.toByte() })
        assertArrayEquals(byteArrayOf(), coordinatorCopy)
        assertEquals(AndroidRecoverySession.Phase.COMMITTING, f.session.phase)
        f.clock += 1_000
        f.session.requireLive()
        assertEquals(expectedWorkDeadline, f.session.workDeadline)
        assertCode(VaultFailureCode.CORRUPT) {
            f.session.commit({ _, _ -> fail(); true }, { _, _ -> fail(); true })
        }
        f.session.close()
        assertEquals(0, f.native.aborts) // The accepted coordinator owns cancellation.
        coordinatorCopy!!.fill(0)
    }

    @Test fun rejectedAdmissionCleansExactDraftAndCannotRetryConfirmation() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.complete()
        assertFalse(f.session.commit({ _, _ -> false }, { _, _ -> fail(); false }))
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(1, f.native.aborts)
        assertFalse(f.native.owned)
        assertCode(VaultFailureCode.CANCELLED) {
            f.session.commit({ _, _ -> fail(); true }, { _, _ -> fail(); true })
        }
    }

    @Test fun explicitCloseAfterLongQuizErasesTheDraftAndOptions() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.startQuiz()
        f.answer(0)
        f.clock += 901_000
        assertNotNull(f.session.quizOption(0))
        f.session.close()
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertNull(f.session.quizOption(0))
        assertEquals(1, f.native.aborts)
        f.session.close()
        assertEquals(1, f.native.aborts)
    }


    @Test fun restoreEntryClearsOnCloseBeforeAnyNativeDraftExists() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.choose(123)
        f.session.type('a')
        f.clock += 901_000
        f.session.type('b')
        f.session.close()
        assertEquals(0, f.session.selectedCount)
        assertEquals(0, f.session.prefixLength)
        assertEquals(0, f.native.restores)
    }

    @Test fun malformedSuccessfulCreateMustConfirmResetWithoutKnownToken() {
        val native = SyntheticRecoveryNative().also { it.tokenBytes = 31 }
        assertCode(VaultFailureCode.NATIVE) {
            AndroidRecoverySession(native, { 0 }, AndroidRecoverySession.Mode.CREATE)
        }
        assertEquals(1, native.resets)
        assertFalse(native.owned)
        assertTrue(native.packets.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun malformedWordsOrChallengeAbortsRatherThanOfferingConfirmation() {
        val native = SyntheticRecoveryNative().also { it.wordValue = 2048 }
        assertCode(VaultFailureCode.NATIVE) {
            AndroidRecoverySession(native, { 0 }, AndroidRecoverySession.Mode.CREATE)
        }
        assertEquals(1, native.aborts)
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.native.invalidQuizOptions = true
        assertCode(VaultFailureCode.NATIVE) { f.session.startQuiz() }
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertFalse(f.native.owned)
    }

    @Test fun unknownAbortRequiresConfirmedResetAndFailedCleanupIsVisible() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.native.abortStatus = 9
        f.native.resetSucceeds = false
        assertCode(VaultFailureCode.STORAGE) { f.session.close() }
        assertEquals(1, f.native.resets)
        assertTrue(f.native.owned)
        assertTrue(f.native.tokenReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertCode(VaultFailureCode.STORAGE) { f.session.close() }
        assertEquals(1, f.native.resets)
    }

    @Test fun failedBeginCannotResetAnExistingNativeOwner() {
        val f = Fixture(AndroidRecoverySession.Mode.RESTORE)
        f.enterPhrase()
        f.native.owned = true
        f.native.restoreStatus = 9
        assertCode(VaultFailureCode.NATIVE) { f.session.beginConfirmation() }
        assertTrue(f.native.owned)
        assertEquals(0, f.native.resets)
        assertEquals(0, f.native.aborts)
    }

    @Test fun staleAdmissionCannotResetAReplacementOwnerAfterUnknownAbort() {
        val admission = AndroidRustAdmission()
        val first = admission.ticket()
        val native = SyntheticRecoveryNative()
        val guarded = object : RecoveryNative by native {
            override fun reset() = admission.dispatch(first) { native.reset() } ?: false
        }
        val session = AndroidRecoverySession(guarded, { 0 }, AndroidRecoverySession.Mode.CREATE)
        admission.transition { Unit }
        native.abortStatus = 6
        assertCode(VaultFailureCode.STORAGE) { session.close() }
        assertEquals(0, native.resets)
        assertTrue(native.owned)
    }

    private fun assertCode(expected: VaultFailureCode, body: () -> Unit) {
        try { body(); fail("Expected a stable vault failure") }
        catch (failure: VaultFailure) { assertEquals(expected, failure.code) }
    }
}
