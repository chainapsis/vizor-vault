package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import java.security.MessageDigest
import java.security.SecureRandom

/** Secret/session owner only. Flutter owns every setup view and input control. */
internal class AndroidRecoveryOwner(
    private val workEffects: PrivateWorkEffects,
    private val activity: Activity,
    private val newSession: () -> AndroidRecoverySession,
    private val profile: AndroidVaultProfile,
    private val coordinator: AndroidVaultCoordinator,
    private val mode: AndroidRecoverySession.Mode,
    private var setupMethod: WalletCredentialMethod = WalletCredentialMethod.PIN,
    private val setupUseBiometrics: Boolean = false,
    private val safe: () -> Boolean,
    private val publicPhase: (SetupBackupPhase, Boolean) -> Unit,
    private val credentialAccepted: () -> Unit = {},
    private val credentialRewound: () -> Unit = {},
    private val credentialCancelled: () -> Unit = {},
    private var completion: ((Result<Unit>) -> Unit)?,
) : AutoCloseable {
    private var recoverySession: AndroidRecoverySession? = null
    private val session get() = checkNotNull(recoverySession)
    private var setupAuthorization: ByteArray? = null
    private var cancelSetupCheck: (() -> Unit)? = null
    private var setupCheckPending = false
    private var retirementAfterCheck: (() -> Unit)? = null
    private val checkWaiters = mutableListOf<() -> Unit>()
    private var credentialOwner: CredentialOperationOwner? = null
    private var passcode: CredentialSecurityOwner? = null
    private var returningToChoice = false
    private var closed = false
    private var pendingAfterCredential = false
    private var publicDetached = false
    private var currentPublicPhase: SetupBackupPhase? = null
    private var setupWordsRevealed = false
    private var wantsBiometrics = setupUseBiometrics
    private var biometricLater = false
    private var biometricEnrollment: AndroidVaultBiometrics.PendingEnrollment? = null
    private var biometricPrompt: AutoCloseable? = null
    private var inputOperation: String? = null
    private var inputToken: ByteArray? = null
    private var inputWork: PrivateWorkRegistration? = null
    private val random = SecureRandom()
    private val submission by lazy {
        AndroidRecoverySubmission(session, profile, coordinator) { code, _ -> finish(failure(code)) }
    }

    val isPubliclyDetached get() = !closed && publicDetached && passcode == null &&
        biometricPrompt == null && !setupCheckPending
    val acceptedCreateSave get() = mode == AndroidRecoverySession.Mode.CREATE &&
        recoverySession != null && submission.wasAccepted
    val restoreInputActive get() = isPubliclyDetached && mode == AndroidRecoverySession.Mode.RESTORE &&
        currentPublicPhase == SetupBackupPhase.RESTORE_INPUT && session.phase == AndroidRecoverySession.Phase.ENTERING
    val quizRound get() = session.quizIndex?.plus(1)
    val quizTriesLeft get() = session.quizTriesLeft
    val quizGeneration get() = session.quizGeneration
    val quizWrong get() = session.quizWrong || session.phase == AndroidRecoverySession.Phase.EXHAUSTED

    fun start(credential: CredentialOperationOwner) {
        check(Looper.myLooper() == Looper.getMainLooper() && !closed && recoverySession == null && safe())
        credentialOwner = credential
        publicDetached = false
        startCredential(setupMethod)
    }

    fun detachForPublic(): Boolean = isPubliclyDetached

    private fun publishCurrent() {
        if (closed) return
        session.requireLive()
        val next = when {
            mode == AndroidRecoverySession.Mode.RESTORE && session.phase == AndroidRecoverySession.Phase.ENTERING -> SetupBackupPhase.RESTORE_INPUT
            mode == AndroidRecoverySession.Mode.CREATE && session.phase == AndroidRecoverySession.Phase.REVEALING ->
                if (setupWordsRevealed) SetupBackupPhase.WORDS_READY else SetupBackupPhase.INTRODUCTION
            mode == AndroidRecoverySession.Mode.CREATE && session.quizVerified -> SetupBackupPhase.CONFIRMED
            mode == AndroidRecoverySession.Mode.CREATE && session.phase == AndroidRecoverySession.Phase.CONFIRMING && session.quizIndex != null -> SetupBackupPhase.QUIZ_READY
            mode == AndroidRecoverySession.Mode.CREATE && session.phase == AndroidRecoverySession.Phase.EXHAUSTED -> SetupBackupPhase.EXHAUSTED
            mode == AndroidRecoverySession.Mode.CREATE && session.phase == AndroidRecoverySession.Phase.COMMITTING && submission.hasAcceptedWork -> SetupBackupPhase.SAVING
            else -> null
        } ?: return
        check(safe() && isPubliclyDetached)
        if (currentPublicPhase != next) {
            currentPublicPhase = next
            publicPhase(next, next == SetupBackupPhase.INTRODUCTION && biometricLater)
        }
    }

    fun beginInput(operation: String): ByteArray {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (!restoreInputActive || !safe()) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (inputOperation != null || inputToken != null) throw VaultFailure(VaultFailureCode.BUSY)
        require(CredentialOperationProtocol.operation(operation))
        val work = workEffects.begin(RustPrivateWork.SETUP) { interrupt() }
            ?: throw VaultFailure(VaultFailureCode.BUSY)
        if (!work.phase(PrivateWorkPhase.RETAINED)) {
            work.end(confirmed = true)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        val token = ByteArray(32)
        try { random.nextBytes(token) } catch (_: Exception) {
            token.fill(0)
            throw VaultFailure(if (work.end(confirmed = true)) VaultFailureCode.UNAVAILABLE else VaultFailureCode.STORAGE)
        }
        inputWork = work
        inputOperation = operation
        inputToken = token
        return token.copyOf()
    }

    /** Adopt indices before returning; no borrowed packet survives this call. */
    fun submitInput(operation: String, token: ByteArray, indices: ByteArray): Boolean {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (!restoreInputActive || !safe() || inputWork?.live != true || inputOperation != operation || token.size != 32 ||
            inputToken?.let { MessageDigest.isEqual(it, token) } != true)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        val work = inputWork.also { inputWork = null }
        clearInput()
        try {
          try {
            session.adoptRestoreIndices(indices)
          } catch (error: VaultFailure) {
            if (error.code != VaultFailureCode.CORRUPT || !session.readyForConfirmation) throw error
            session.restartRestore()
            return false
          }
          saveVerifiedDraft()
          return true
        } finally {
            if (work?.end(confirmed = true) == false) throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }

    fun cancelInput(operation: String): Boolean {
        if (inputOperation != operation) return false
        retireInput()
        return true
    }

    private fun retireInput() {
        val work = inputWork.also { inputWork = null }
        clearInput()
        if (work?.end(confirmed = true) == false) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    private fun clearInput() {
        inputOperation = null
        inputToken?.fill(0)
        inputToken = null
    }

    fun continuePublicBackup(action: String) {
        if (!isPubliclyDetached || mode != AndroidRecoverySession.Mode.CREATE || !safe())
            throw VaultFailure(VaultFailureCode.CANCELLED)
        session.requireLive()
        when (action) {
            "revealWords" -> {
                check(currentPublicPhase == SetupBackupPhase.INTRODUCTION && session.phase == AndroidRecoverySession.Phase.REVEALING)
                setupWordsRevealed = true
            }
            "showWordsAgain" -> {
                check(currentPublicPhase == SetupBackupPhase.EXHAUSTED && session.phase == AndroidRecoverySession.Phase.EXHAUSTED)
                session.returnToQuizWords()
                setupWordsRevealed = true
            }
            "beginQuiz" -> {
                check(currentPublicPhase == SetupBackupPhase.WORDS_READY && session.phase == AndroidRecoverySession.Phase.REVEALING)
                session.startQuiz()
                setupWordsRevealed = false
            }
            "save" -> {
                check(currentPublicPhase == SetupBackupPhase.CONFIRMED && session.quizVerified)
                saveVerifiedDraft()
                return
            }
            "resumeDisplay" -> session.resumeDisplay()
            else -> throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
        currentPublicPhase = null
        publishCurrent()
    }

    fun consumePublicWords(request: WordDisplayRequest): WordDisplayReply.Words {
        if (!isPubliclyDetached || currentPublicPhase != SetupBackupPhase.WORDS_READY || !safe())
            throw VaultFailure(VaultFailureCode.CANCELLED)
        session.consumeDisplayWords()
        return WordDisplayReply.Words(request, session.dictionary, session::wordIndex, session::clearDisplayWords)
    }
    fun clearPublicWords() { recoverySession?.clearDisplayWords() }
    fun suspendDisplay() {
        recoverySession?.clearDisplayWords()
        recoverySession?.discardDisplayChoices()
    }
    fun choosePublicQuiz(generation: Long, position: Int) {
        if (!isPubliclyDetached || currentPublicPhase != SetupBackupPhase.QUIZ_READY || !safe())
            throw VaultFailure(VaultFailureCode.CANCELLED)
        session.chooseQuiz(generation, position)
    }
    fun advancePublicQuiz() {
        if (!isPubliclyDetached || currentPublicPhase != SetupBackupPhase.QUIZ_READY || !safe())
            throw VaultFailure(VaultFailureCode.CANCELLED)
        currentPublicPhase = null
        publishCurrent()
    }
    fun consumePublicQuiz(request: WordDisplayRequest): WordDisplayReply.Words {
        if (!isPubliclyDetached || currentPublicPhase != SetupBackupPhase.QUIZ_READY || request.round != quizRound || !safe())
            throw VaultFailure(VaultFailureCode.CANCELLED)
        val indices = session.takeQuizChoices()
        return WordDisplayReply.Words(request, session.dictionary, { position ->
            if (position !in 0..4) null else ((indices[position * 2].toInt() and 255) shl 8) or
                (indices[position * 2 + 1].toInt() and 255)
        }, { indices.fill(0) }, session.quizTriesLeft)
    }

    private fun startCredential(method: WalletCredentialMethod) {
        val operation = credentialOwner ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        returningToChoice = false
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { credential, reply ->
            setupCheckPending = true
            cancelSetupCheck = coordinator.checkRecoveryPIN(profile, credential) { result ->
                setupCheckPending = false
                cancelSetupCheck = null
                setupAuthorization = result.getOrNull()
                if (closed) retirementAfterCheck?.invoke() else reply(result.map { ByteArray(0) })
                val waiters = checkWaiters.toList()
                checkWaiters.clear()
                waiters.forEach { it() }
            }.takeIf { setupCheckPending }
        }
        passcode = operation.credential(CredentialSecurityRequest(
            operation.operation, WalletPasscodePurpose.SET, method,
            deadline = { null },
            current = { !closed && !publicDetached && recoverySession == null },
            attempt = attempt,
            cancel = { done ->
                returningToChoice = !closed && recoverySession == null && operation.isExplicitRevoke
                cancelCredentialCheck(done)
            },
            rewound = {
                check(!closed && recoverySession == null && !setupCheckPending && setupAuthorization == null)
                passcode = null
                credentialRewound()
            },
            completed = { result ->
                passcode = null
                if (!closed) {
                    if (returningToChoice) {
                        returningToChoice = false
                        publicDetached = true
                        credentialCancelled()
                    } else if (result.isSuccess && setupAuthorization != null) {
                        credentialAccepted()
                        if (wantsBiometrics) startBiometric() else continueAfterCredential()
                    } else finish(Result.failure(result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.STORAGE)))
                }
            },
        ))
    }

    private fun cancelCredentialCheck(done: (Result<Unit>) -> Unit) {
        val release = {
            val token = setupAuthorization
            setupAuthorization = null
            if (token == null) done(Result.success(Unit)) else coordinator.releaseRecoveryPIN(token, done)
        }
        if (setupCheckPending) { checkWaiters += release; cancelSetupCheck?.invoke() } else release()
    }
    fun resumeCredential(operation: CredentialOperationOwner) {
        check(!closed && recoverySession == null && passcode == null && !setupCheckPending && setupAuthorization == null && safe())
        credentialOwner = operation
        publicDetached = false
        startCredential(setupMethod)
    }
    fun restartCredential(operation: CredentialOperationOwner, method: WalletCredentialMethod, biometrics: Boolean) {
        check(isPubliclyDetached && recoverySession == null && setupAuthorization == null)
        setupMethod = method
        wantsBiometrics = biometrics
        resumeCredential(operation)
    }

    private fun startBiometric() {
        biometricPrompt = AndroidVaultBiometrics.beginEnrollment(activity, setupMethod,
            setupPromptError = {}) { outcome, enrollment ->
            biometricPrompt = null
            if (closed) {
                if (outcome == AndroidVaultBiometrics.Outcome.STORAGE) AndroidVaultStorageGate.process.block()
                closeEnrollment(enrollment)
            } else if (outcome == AndroidVaultBiometrics.Outcome.SUCCESS && enrollment != null) {
                if (!closeEnrollment(biometricEnrollment)) {
                    closeEnrollment(enrollment)
                    finish(failure(VaultFailureCode.STORAGE))
                } else {
                    biometricEnrollment = enrollment
                    continueAfterCredential()
                }
            } else if (!closeEnrollment(enrollment) || outcome == AndroidVaultBiometrics.Outcome.STORAGE ||
                outcome == AndroidVaultBiometrics.Outcome.SUCCESS) {
                finish(failure(VaultFailureCode.STORAGE))
            } else {
                wantsBiometrics = false
                biometricLater = true
                continueAfterCredential()
            }
        }
    }
    private fun continueAfterCredential() {
        try {
            if (!safe()) { pendingAfterCredential = true; return }
            pendingAfterCredential = false
            recoverySession = newSession()
            publicDetached = true
            publishCurrent()
        } catch (error: Exception) { finish(Result.failure(error)) }
    }
    fun resume() {
        if (!closed && pendingAfterCredential && safe()) continueAfterCredential()
    }
    private fun saveVerifiedDraft() {
        val authorization = setupAuthorization ?: throw VaultFailure(VaultFailureCode.CANCELLED)
        val enrollment = biometricEnrollment
        biometricEnrollment = null
        try { submission.submit(ByteArray(0), authorization, enrollment) { finish(it) } }
        catch (error: Exception) {
            if (!closeEnrollment(enrollment)) throw VaultFailure(VaultFailureCode.STORAGE)
            throw error
        }
        if (!closed) publishCurrent()
    }

    override fun close() = finish(failure(if (recoverySession?.phase == AndroidRecoverySession.Phase.EXHAUSTED)
        VaultFailureCode.BACKUP_EXHAUSTED else VaultFailureCode.CANCELLED))
    fun interrupt() = finish(failure(if (recoverySession?.phase == AndroidRecoverySession.Phase.COMMITTING)
        VaultFailureCode.INACTIVE else VaultFailureCode.RECOVERY_INTERRUPTED))
    fun cancelSetup(reason: VaultFailureCode) {
        when (reason) {
            VaultFailureCode.CANCELLED -> close()
            VaultFailureCode.INACTIVE, VaultFailureCode.RECOVERY_INTERRUPTED -> interrupt()
            else -> finish(failure(reason))
        }
    }
    private fun finish(result: Result<Unit>) {
        if (closed) return
        closed = true
        val work = inputWork.also { inputWork = null }
        clearInput()
        val prompt = biometricPrompt.also { biometricPrompt = null }
        val enrollment = biometricEnrollment.also { biometricEnrollment = null }
        val promptClean = runCatching { prompt?.close() }.isSuccess
        val biometricClean = closeEnrollment(enrollment) && promptClean
        passcode?.close(); passcode = null
        val callback = completion
        completion = null
        val retired: (Result<Unit>) -> Unit = { cleanup ->
            val workClean = work?.end(confirmed = cleanup.isSuccess && biometricClean) != false
            val committed = if (recoverySession != null) submission.terminalOutcome else null
            callback?.invoke(when {
                cleanup.isFailure || !biometricClean || !workClean -> failure(VaultFailureCode.STORAGE)
                committed?.isSuccess == true -> committed
                (committed?.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE -> committed
                else -> result
            })
        }
        val retire: () -> Unit = {
            retirementAfterCheck = null
            val finishCleanup: (Result<Unit>) -> Unit = { draft ->
                val token = setupAuthorization
                setupAuthorization = null
                if (token == null) retired(draft)
                else coordinator.releaseRecoveryPIN(token) { pin -> retired(if (draft.isSuccess) pin else draft) }
            }
            if (recoverySession != null) submission.cancel(finishCleanup) else finishCleanup(Result.success(Unit))
        }
        if (setupCheckPending) { retirementAfterCheck = retire; cancelSetupCheck?.invoke() } else retire()
    }
    private fun closeEnrollment(enrollment: AndroidVaultBiometrics.PendingEnrollment?): Boolean = try {
        enrollment?.close(); true
    } catch (_: Exception) { AndroidVaultStorageGate.process.block(); false }
    private fun failure(code: VaultFailureCode): Result<Unit> = Result.failure(VaultFailure(code))
}
