package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.time.YearMonth
import org.junit.Assert.*
import org.junit.Test

// Public synthetic dictionary and word indices. This is not a BIP39 or device
// test; native ABI tests independently verify the real dictionary and checksum.
internal class SyntheticRecoveryNative : RecoveryNative {
    val dictionaryWords = (0 until 2048).map { index ->
        charArrayOf('a', ('a'.code + index / 676).toChar(),
            ('a'.code + index / 26 % 26).toChar(), ('a'.code + index % 26).toChar()).concatToString()
    }
    val packets = mutableListOf<ByteArray>()
    val tokenReferences = mutableListOf<ByteArray>()
    var owned = false
    var creates = 0
    var diceCreates = 0
    var diceRolls = 0
    var diceAppendCalls = 0
    var diceUndoCalls = 0
    var diceFinishStatus = 0
    var diceAppendStatus = 0
    var restores = 0
    var challenges = 0
    var aborts = 0
    var resets = 0
    var restoreStatus = 0
    var tokenBytes = 32
    var challengeBytes = byteArrayOf(1, 12, 23)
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
    override fun createDice(): ByteArray {
        diceCreates++
        if (owned) return packet(byteArrayOf(), 4)
        owned = true
        diceRolls = 0
        return packet(ByteArray(tokenBytes) { (10 + diceCreates).toByte() })
    }
    override fun diceBaseWords(token: ByteArray): ByteArray {
        tokenReferences.add(token)
        return packet(ByteBuffer.allocate(48).apply { repeat(24) { putShort(wordValue.toShort()) } }.array())
    }
    override fun diceAppend(token: ByteArray, face: Int): ByteArray {
        tokenReferences.add(token)
        diceAppendCalls++
        if (diceAppendStatus != 0) return packet(byteArrayOf(), diceAppendStatus)
        diceRolls++
        return packet(byteArrayOf((diceRolls ushr 8).toByte(), diceRolls.toByte()))
    }
    override fun diceUndo(token: ByteArray): ByteArray {
        tokenReferences.add(token)
        diceUndoCalls++
        diceRolls = maxOf(0, diceRolls - 1)
        return packet(byteArrayOf((diceRolls ushr 8).toByte(), diceRolls.toByte()))
    }
    override fun diceFinish(token: ByteArray): Int {
        tokenReferences.add(token)
        return diceFinishStatus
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
    override fun challenge(token: ByteArray): ByteArray {
        tokenReferences.add(token)
        challenges++
        return packet(challengeBytes)
    }
    var backupCheckCalls = 0
    var backupCheckResult = 2L
    var checkedAnswers: ByteArray? = null
    override fun checkConfirmation(token: ByteArray, answers: ByteArray): Long {
        tokenReferences.add(token)
        checkedAnswers = answers
        backupCheckCalls++
        if ((backupCheckResult ushr 32).toInt() == 25) owned = false
        return backupCheckResult
    }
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
        fun enterAnswers() { repeat(3) { choose(it) } }
    }

    @Test fun backupCheckMustMatchBeforeSaveAndDoesNotStartWorkDeadline() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation(); f.enterAnswers()
        assertCode(VaultFailureCode.CORRUPT) { f.session.commit({ _, _ -> fail(); false }, { _, _ -> fail(); false }) }
        assertNull(f.session.workDeadline)
        f.native.backupCheckResult = (24L shl 32) or 2L
        f.native.challengeBytes = byteArrayOf(4, 15, 5)
        assertEquals(AndroidRecoverySession.BackupCheck.RETRY, f.session.checkConfirmation())
        assertEquals(listOf(4, 15, 5), (0..2).map(f.session::confirmationSlotPosition))
        assertEquals(0, f.session.answerCount)
        assertTrue(f.native.checkedAnswers!!.all { it == 0.toByte() })
        assertTrue(f.session.confirmationMismatch)
        assertNull(f.session.workDeadline)
        f.enterAnswers(); f.native.backupCheckResult = 0L
        assertEquals(AndroidRecoverySession.BackupCheck.MATCHED, f.session.checkConfirmation())
        assertTrue(f.session.confirmationMatched)
        assertNull(f.session.workDeadline)
        f.session.showWordsAgain(); f.session.beginConfirmation()
        assertEquals(listOf(4, 15, 5), (0..2).map(f.session::confirmationSlotPosition))
        f.enterAnswers()
        assertFalse(f.session.confirmationMatched)
        assertEquals(AndroidRecoverySession.BackupCheck.MATCHED, f.session.checkConfirmation())
        assertEquals(3, f.native.backupCheckCalls)
        f.session.close()
    }

    @Test fun knownExhaustionClearsExactTokenAndLateCloseCannotResetReplacement() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation(); f.enterAnswers()
        f.native.backupCheckResult = 25L shl 32
        assertEquals(AndroidRecoverySession.BackupCheck.EXHAUSTED, f.session.checkConfirmation())
        assertEquals(AndroidRecoverySession.Phase.EXHAUSTED, f.session.phase)
        assertEquals(0, f.session.answerCount)
        assertTrue(f.native.checkedAnswers!!.all { it == 0.toByte() })
        assertNull(f.session.workDeadline)
        // Another native owner exists before an old overlay/background close.
        f.native.owned = true
        f.native.abortStatus = 6
        f.session.close(); f.session.close()
        assertEquals(0, f.native.aborts)
        assertEquals(0, f.native.resets)
        assertTrue(f.native.owned)
    }

    @Test fun exhaustedCreationStartsOnlyAFreshDraftAndNewChallenge() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation(); f.enterAnswers()
        val oldToken = f.native.tokenReferences.last()
        f.native.backupCheckResult = 25L shl 32
        f.session.checkConfirmation()
        assertTrue(oldToken.all { it == 0.toByte() })
        f.native.wordValue = 7
        f.native.challengeBytes = byteArrayOf(2, 13, 22)
        f.session.createNewWalletAfterExhaustion()
        assertEquals(2, f.native.creates)
        assertEquals(AndroidRecoverySession.Phase.REVEALING, f.session.phase)
        assertEquals(24, f.session.selectedCount)
        assertEquals(7, f.session.wordIndex(0))
        assertEquals(0, f.session.answerCount)
        assertFalse(f.session.confirmationMatched)
        assertFalse(f.session.confirmationMismatch)
        assertNull(f.session.workDeadline)
        assertEquals(0, f.native.aborts)
        assertEquals(0, f.native.resets)
        assertCode(VaultFailureCode.CORRUPT) { f.session.createNewWalletAfterExhaustion() }
        assertEquals(2, f.native.creates)
        f.session.beginConfirmation()
        assertEquals(2, f.native.challenges)
        assertEquals(listOf(2, 13, 22), (0..2).map(f.session::confirmationSlotPosition))
        assertTrue((0..2).all { f.session.confirmationAnswerIndex(it) == null })
        f.enterAnswers()
        f.native.backupCheckResult = (24L shl 32) or 2L
        assertEquals(AndroidRecoverySession.BackupCheck.RETRY, f.session.checkConfirmation())
        f.session.close()
        assertEquals(1, f.native.aborts)
    }

    @Test fun exhaustedDiceCreationStartsANewBaseWithoutOldRollsOrAnswers() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        f.session.finishDiceBasePreview()
        repeat(50) { f.session.appendDice(it % 6 + 1) }
        assertEquals(AndroidRecoverySession.DiceFinish.READY, f.session.finishDice())
        f.session.beginConfirmation(); f.enterAnswers()
        f.native.backupCheckResult = 25L shl 32
        f.session.checkConfirmation()
        f.session.createNewWalletAfterExhaustion()
        assertEquals(AndroidRecoverySession.Phase.DICE_BASE, f.session.phase)
        assertEquals(2, f.native.diceCreates)
        assertEquals(0, f.native.creates)
        assertEquals(0, f.native.diceRolls)
        assertEquals(0, f.session.diceCount)
        assertFalse(f.session.diceRestartRequired)
        assertEquals(0, f.session.answerCount)
        assertFalse(f.session.confirmationMatched)
        assertNull(f.session.workDeadline)
        assertEquals(0, f.native.resets)
        f.session.close()
    }

    @Test fun freshCreationIsUnavailableBeforeExhaustionAndAfterClose() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertCode(VaultFailureCode.CORRUPT) { f.session.createNewWalletAfterExhaustion() }
        f.session.beginConfirmation(); f.enterAnswers()
        f.native.backupCheckResult = (24L shl 32) or 2L
        f.session.checkConfirmation()
        assertCode(VaultFailureCode.CORRUPT) { f.session.createNewWalletAfterExhaustion() }
        assertEquals(1, f.native.creates)
        f.session.close()
        assertCode(VaultFailureCode.CANCELLED) { f.session.createNewWalletAfterExhaustion() }
        val restored = Fixture(AndroidRecoverySession.Mode.RESTORE)
        assertCode(VaultFailureCode.CORRUPT) { restored.session.createNewWalletAfterExhaustion() }
        assertEquals(0, restored.native.creates)
        restored.session.close()
    }

    @Test fun failedFreshCreationCannotResetAnotherOwnerOrLeaveRestartEnabled() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation(); f.enterAnswers()
        f.native.backupCheckResult = 25L shl 32
        f.session.checkConfirmation()
        f.native.owned = true // Another draft wins native admission.
        assertCode(VaultFailureCode.BUSY) { f.session.createNewWalletAfterExhaustion() }
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertTrue(f.native.owned)
        assertEquals(0, f.native.resets)
        assertEquals(0, f.native.aborts)
        assertCode(VaultFailureCode.CANCELLED) { f.session.createNewWalletAfterExhaustion() }
    }

    @Test fun failedFreshWordReadRetiresOnlyItsNewDraft() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation(); f.enterAnswers()
        f.native.backupCheckResult = 25L shl 32
        f.session.checkConfirmation()
        f.native.wordValue = 2048
        assertCode(VaultFailureCode.NATIVE) { f.session.createNewWalletAfterExhaustion() }
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(1, f.native.aborts)
        assertEquals(0, f.native.resets)
        assertFalse(f.native.owned)
        assertTrue(f.native.tokenReferences.all { token -> token.all { it == 0.toByte() } })
        assertNull(f.session.workDeadline)
    }

    @Test fun uncertainFreshDraftCleanupBlocksFurtherCreation() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation(); f.enterAnswers()
        f.native.backupCheckResult = 25L shl 32
        f.session.checkConfirmation()
        f.native.tokenBytes = 31 // Malformed success cannot establish exact ownership.
        f.native.resetSucceeds = false
        assertCode(VaultFailureCode.STORAGE) { f.session.createNewWalletAfterExhaustion() }
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertCode(VaultFailureCode.STORAGE) { f.session.close() }
        assertEquals(1, f.native.resets)
        assertCode(VaultFailureCode.CANCELLED) { f.session.createNewWalletAfterExhaustion() }
        assertEquals(2, f.native.creates)
    }

    @Test fun confirmationCanvasReadsOnlyTheRequestedSlotAndActualEnteredAnswer() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertNull(f.session.confirmationSlotPosition(0))
        assertNull(f.session.confirmationAnswerIndex(0))
        f.session.beginConfirmation()
        assertEquals(listOf(1, 12, 23), (0..2).map(f.session::confirmationSlotPosition))
        assertTrue((0..2).all { f.session.confirmationAnswerIndex(it) == null })
        assertNull(f.session.confirmationSlotPosition(-1))
        assertNull(f.session.confirmationSlotPosition(3))
        f.choose(3) // Deliberately different from the generated word index zero.
        assertEquals(3, f.session.confirmationAnswerIndex(0))
        assertNull(f.session.confirmationAnswerIndex(-1))
        assertNull(f.session.confirmationAnswerIndex(1))
        assertEquals(1, f.session.answerCount)
        assertEquals(12, f.session.confirmationPosition())
        f.session.showWordsAgain()
        assertNull(f.session.confirmationSlotPosition(0))
        assertNull(f.session.confirmationAnswerIndex(0))
        f.session.close()
        assertThrows(VaultFailure::class.java) { f.session.confirmationSlotPosition(0) }
        assertThrows(VaultFailure::class.java) { f.session.confirmationAnswerIndex(0) }
    }

    @Test fun creationKeepsExactDraftAcrossRepeatedReveal() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertEquals(AndroidRecoverySession.Phase.REVEALING, f.session.phase)
        assertEquals(24, f.session.selectedCount)
        assertEquals(0, f.session.wordIndex(23))
        f.session.beginConfirmation()
        assertEquals(1, f.session.confirmationPosition())
        f.choose(3)
        f.clock += 150_000
        f.session.showWordsAgain()
        f.session.beginConfirmation()
        assertEquals(1, f.native.creates)
        assertEquals(1, f.native.challenges)
        assertEquals(0, f.session.answerCount)
        assertTrue(f.native.tokenReferences.all { it === f.native.tokenReferences.first() })
        f.session.close()
        assertEquals(1, f.native.aborts)
        assertTrue(f.native.tokenReferences.all { bytes -> bytes.all { it == 0.toByte() } })
        assertTrue(f.native.packets.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun diceCreationKeepsOneTokenAcrossBaseRollsAndBackup() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        assertEquals(AndroidRecoverySession.Phase.DICE_BASE, f.session.phase)
        assertEquals(24, f.session.selectedCount)
        assertEquals(0, f.session.wordIndex(23))
        f.session.finishDiceBasePreview()
        assertEquals(AndroidRecoverySession.Phase.DICE_ENTRY, f.session.phase)
        assertEquals(0, f.session.selectedCount)
        assertNull(f.session.wordIndex(0))
        repeat(50) { index -> assertTrue(f.session.appendDice(index % 6 + 1)) }
        assertEquals(50, f.session.diceCount)
        assertEquals(AndroidRecoverySession.DiceFinish.READY, f.session.finishDice())
        assertEquals(AndroidRecoverySession.Phase.REVEALING, f.session.phase)
        assertEquals(24, f.session.selectedCount)
        assertEquals(0, f.session.diceCount)
        assertEquals(1, f.native.diceCreates)
        assertEquals(0, f.native.creates)
        assertTrue(f.native.tokenReferences.all { it === f.native.tokenReferences.first() })
        f.session.close()
        assertEquals(1, f.native.aborts)
        assertTrue(f.native.tokenReferences.all { bytes -> bytes.all { it == 0.toByte() } })
    }

    @Test fun editingNeverCreatesAProtectedWorkDeadline() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        assertNull(f.session.workDeadline)
        f.clock += 901_000
        f.session.requireLive()
        assertNull(f.session.workDeadline)
        f.session.close()
    }

    @Test fun shortAndBiasedFinishKeepTheExactDiceDraftEditable() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        f.session.finishDiceBasePreview()
        repeat(49) { f.session.appendDice(it % 6 + 1) }
        f.native.diceFinishStatus = 17
        assertEquals(AndroidRecoverySession.DiceFinish.TOO_FEW, f.session.finishDice())
        assertEquals(AndroidRecoverySession.Phase.DICE_ENTRY, f.session.phase)
        assertEquals(49, f.session.diceCount)
        f.session.appendDice(2)
        f.native.diceFinishStatus = 18
        assertEquals(AndroidRecoverySession.DiceFinish.BIASED, f.session.finishDice())
        assertEquals(AndroidRecoverySession.Phase.DICE_ENTRY, f.session.phase)
        assertEquals(50, f.session.diceCount)
        f.native.diceFinishStatus = 0
        assertEquals(AndroidRecoverySession.DiceFinish.READY, f.session.finishDice())
        f.session.close()
    }

    @Test fun diceUndoAndLimitUseOnlyAuthoritativeNativeCount() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        f.session.finishDiceBasePreview()
        assertTrue(f.session.appendDice(6))
        assertEquals(1, f.session.diceCount)
        assertTrue(f.session.undoDice())
        assertEquals(0, f.session.diceCount)
        f.native.diceAppendStatus = 13
        assertFalse(f.session.appendDice(1))
        assertEquals(0, f.session.diceCount)
        assertEquals(AndroidRecoverySession.Phase.DICE_ENTRY, f.session.phase)
        assertCode(VaultFailureCode.CORRUPT) { f.session.appendDice(0) }
        f.session.close()
    }

    @Test fun diceErrorOrStaleCountNeverOverwritesTheLastAuthoritativeCount() {
        val stale = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        stale.session.finishDiceBasePreview()
        stale.session.appendDice(1)
        stale.native.diceAppendStatus = 2
        assertCode(VaultFailureCode.NATIVE) { stale.session.appendDice(2) }
        assertEquals(1, stale.session.diceCount)
        assertEquals(AndroidRecoverySession.Phase.DICE_ENTRY, stale.session.phase)
        stale.session.close()

        val discontinuous = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        discontinuous.session.finishDiceBasePreview()
        discontinuous.native.diceRolls = 4
        assertCode(VaultFailureCode.NATIVE) { discontinuous.session.appendDice(1) }
        assertEquals(0, discontinuous.session.diceCount)
        assertEquals(AndroidRecoverySession.Phase.DICE_ENTRY, discontinuous.session.phase)
        discontinuous.session.close()
    }

    @Test fun biasedMaximumCannotAcceptAnotherRollAndRequiresCancellation() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        f.session.finishDiceBasePreview()
        repeat(AndroidRecoverySession.MAX_DICE_ROLLS) { f.session.appendDice(it % 6 + 1) }
        f.native.diceFinishStatus = 18
        assertEquals(AndroidRecoverySession.DiceFinish.BIASED, f.session.finishDice())
        assertEquals(AndroidRecoverySession.MAX_DICE_ROLLS, f.session.diceCount)
        assertTrue(f.session.diceRestartRequired)
        val appendCalls = f.native.diceAppendCalls
        f.native.diceAppendStatus = 13
        assertFalse(f.session.appendDice(1))
        assertFalse(f.session.undoDice())
        assertEquals(appendCalls, f.native.diceAppendCalls)
        assertEquals(0, f.native.diceUndoCalls)
        assertEquals(AndroidRecoverySession.MAX_DICE_ROLLS, f.session.diceCount)
        f.session.close()
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertFalse(f.native.owned)
    }

    @Test fun explicitDiceCloseWipesBaseAndRollsAfterLongForegroundInput() {
        val base = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        base.clock += 901_000
        base.session.finishDiceBasePreview()
        base.session.close()
        assertEquals(AndroidRecoverySession.Phase.CLOSED, base.session.phase)
        assertEquals(0, base.session.selectedCount)
        assertEquals(1, base.native.aborts)

        val rolls = Fixture(AndroidRecoverySession.Mode.CREATE_DICE)
        rolls.session.finishDiceBasePreview()
        rolls.session.appendDice(1)
        rolls.clock += 901_000
        assertTrue(rolls.session.undoDice())
        rolls.session.close()
        assertEquals(AndroidRecoverySession.Phase.CLOSED, rolls.session.phase)
        assertEquals(0, rolls.session.diceCount)
        assertEquals(1, rolls.native.aborts)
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

    @Test fun matchedCreationConfirmationRejectsEditingAndCanRestoreTheWords() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation()
        repeat(3) { f.choose(it) }
        assertEquals(AndroidRecoverySession.BackupCheck.MATCHED, f.session.checkConfirmation())
        assertCode(VaultFailureCode.CANCELLED) { f.session.beginEdit(0) }
        assertEquals(AndroidRecoverySession.Phase.CONFIRMING, f.session.phase)
        assertTrue(f.session.confirmationMatched)
        f.session.showWordsAgain()
        assertEquals(AndroidRecoverySession.Phase.REVEALING, f.session.phase)
        assertEquals(24, f.session.selectedCount)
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
        f.session.beginConfirmation()
        f.enterAnswers()
        assertEquals(AndroidRecoverySession.BackupCheck.MATCHED, f.session.checkConfirmation())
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
        assertArrayEquals(byteArrayOf(0, 0, 0, 1, 0, 2), coordinatorCopy)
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
        f.session.beginConfirmation()
        f.enterAnswers()
        assertEquals(AndroidRecoverySession.BackupCheck.MATCHED, f.session.checkConfirmation())
        assertFalse(f.session.commit({ _, _ -> false }, { _, _ -> fail(); false }))
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(1, f.native.aborts)
        assertFalse(f.native.owned)
        assertCode(VaultFailureCode.CANCELLED) {
            f.session.commit({ _, _ -> fail(); true }, { _, _ -> fail(); true })
        }
    }

    @Test fun explicitCloseAfterLongConfirmationAlwaysErasesTheDraft() {
        val f = Fixture(AndroidRecoverySession.Mode.CREATE)
        f.session.beginConfirmation()
        f.choose(2)
        f.session.type('a')
        f.clock += 901_000
        assertTrue(f.session.candidates().isNotEmpty())
        f.session.close()
        assertEquals(AndroidRecoverySession.Phase.CLOSED, f.session.phase)
        assertEquals(0, f.session.prefixLength)
        assertEquals(0, f.session.answerCount)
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
        f.native.challengeBytes = byteArrayOf(1, 1, 23)
        assertCode(VaultFailureCode.NATIVE) { f.session.beginConfirmation() }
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
