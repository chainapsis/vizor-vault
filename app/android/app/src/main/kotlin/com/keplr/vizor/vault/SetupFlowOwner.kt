package com.keplr.vizor.vault

import java.util.concurrent.atomic.AtomicLong

internal enum class SetupBackupPhase(val wire: String, val action: String?) {
    RESTORE_INPUT("restoreInput", null),
    INTRODUCTION("backupIntroduction", "revealWords"),
    WORDS_READY("wordsReady", "beginQuiz"),
    QUIZ_READY("quizReady", null),
    EXHAUSTED("backupExhausted", "showWordsAgain"),
    CONFIRMED("backupConfirmed", "save"),
    SAVING("saving", null),
}

/** Public correlation only. No native authority or secret material is serialized here. */
internal data class SetupFlowRequest(
    val id: String,
    val generation: Long? = null,
    val revision: Long? = null,
    val launch: RecoveryLaunch? = null,
    val method: WalletCredentialMethod? = null,
    val useBiometrics: Boolean = false,
    val action: String? = null,
) {
    companion object {
        val commands = setOf("beginSetupFlow", "continueSetupFlow", "readSetupFlow",
            "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination")

        fun parse(command: String, arguments: Any?): SetupFlowRequest? {
            val fields = arguments as? Map<*, *> ?: return null
            val keys = when (command) {
                "beginSetupFlow" -> setOf("version", "id", "mode", "profile")
                "continueSetupFlow" -> if ("action" in fields) setOf("version", "id", "generation", "revision", "action")
                    else setOf("version", "id", "generation", "revision", "method", "useBiometrics")
                "awaitSetupCompletion" -> setOf("version", "id", "generation", "revision")
                "readSetupFlow", "cancelSetupFlow", "awaitSetupTermination" -> setOf("version", "id", "generation")
                else -> return null
            }
            if (fields.keys != keys || positiveInteger(fields["version"]) != 1L) return null
            val id = fields["id"] as? String ?: return null
            if (id.length != 64 || id.any { it !in '0'..'9' && it !in 'a'..'f' }) return null
            if (command == "beginSetupFlow") {
                val launch = RecoveryLaunch.parse(mapOf("version" to 1,
                    "mode" to fields["mode"], "profile" to fields["profile"])) ?: return null
                return SetupFlowRequest(id, launch = launch)
            }
            val generation = positiveInteger(fields["generation"]) ?: return null
            val revision = if ("revision" in keys) positiveInteger(fields["revision"]) ?: return null else null
            if (command != "continueSetupFlow") return SetupFlowRequest(id, generation, revision)
            if ("action" in keys) {
                val action = fields["action"] as? String ?: return null
                if (action != "resumeDisplay" && SetupBackupPhase.entries.none { it.action == action }) return null
                return SetupFlowRequest(id, generation, revision, action = action)
            }
            val method = when (fields["method"]) {
                "pin" -> WalletCredentialMethod.PIN
                "password" -> WalletCredentialMethod.PASSWORD
                else -> return null
            }
            val biometrics = fields["useBiometrics"] as? Boolean ?: return null
            return SetupFlowRequest(id, generation, revision, method = method, useBiometrics = biometrics)
        }

        private fun positiveInteger(value: Any?): Long? = when (value) {
            is Int -> value.toLong().takeIf { it > 0 }
            is Long -> value.takeIf { it > 0 }
            else -> null
        }

        fun absent(request: SetupFlowRequest): Map<String, Any> = mapOf(
            "version" to 1, "id" to request.id, "generation" to checkNotNull(request.generation), "phase" to "absent")
    }
}

/** Main-thread owner. Terminal delivery follows the driver's exact storage/UI cleanup. */
internal class SetupFlowOwner(
    private val work: PrivateWorkRegistration,
    val id: String,
    val biometricName: String,
    val biometricAvailability: AndroidVaultBiometrics.Availability,
    private var startNative: ((WalletCredentialMethod, Boolean) -> Unit)?,
    private var cancelNative: ((VaultFailureCode) -> Unit)?,
    private val mode: AndroidRecoverySession.Mode = AndroidRecoverySession.Mode.CREATE,
    private var backupAction: ((String) -> Unit)? = null,
    private var resumeCredential: (() -> Unit)? = null,
) {
    val generation: Long = generations.updateAndGet { previous ->
        check(previous < Long.MAX_VALUE)
        previous + 1
    }
    private var revision = 1L
    private var phase = "lockChoice"
    private var retiring = false
    private var cancellationReason: VaultFailureCode? = null
    val cancellationAllowsAdditionRetry get() = cancellationReason == VaultFailureCode.CANCELLED &&
        (quizEnd == null || quizEnd == "cancelled") && quizCleanupCertain
    private var terminalCode: String? = null
    private val waiters = mutableListOf<(Map<String, Any>) -> Unit>()
    private var continuation: ((Map<String, Any>) -> Unit)? = null
    private var completionWaiter: ((Map<String, Any>) -> Unit)? = null
    private var terminationWaiter: ((Map<String, Any>) -> Unit)? = null
    private var publicNotice = "none"
    private var actionInFlight = false
    private var credentialChoices: Pair<WalletCredentialMethod, Boolean>? = null
    // The last admitted public choice survives a return to lockChoice, as on iOS.
    private var chosenMethod = WalletCredentialMethod.PIN
    private var chosenBiometrics = false
    private var credentialRewound = false
    private var credentialConfirmed = false
    var quizProtected = false
        private set
    var quizReadAnswered = false
        private set
    var quizAdvancePending = false
        private set
    private var releasedWordsRevision: Long? = null
    private var suspendedRevision: Long? = null
    private var suspendedDisplay: WordDisplayRequest? = null
    private var displayAwaitingBorrow = false
    val displaySuspended get() = suspendedRevision != null
    val quizDisplayActive get() = quizProtected && !displaySuspended && !displayAwaitingBorrow

    fun displayReadStarted(request: WordDisplayRequest) {
        check(displayFailure(request) == null)
        displayAwaitingBorrow = false
    }
    private var quizRound: Int? = null
    private var quizTriesLeft: Int? = null
    private var quizEnd: String? = null
    private var quizCleanupCertain = true
    val hasTerminationObserver get() = terminationWaiter != null
    var savingRevision: Long? = null
        private set
    val isTerminal get() = phase in setOf("completed", "cancelled", "cancelledAfterBackupExhaustion", "failed")
    val isSaving get() = phase == SetupBackupPhase.SAVING.wire
    private val isPublic get() = phase == "lockChoice" || SetupBackupPhase.entries.any { it.wire == phase }

    // Actual display borrows remain non-retainable; only this parent survives transient cover.
    fun reportCurrentPhase(): Boolean = work.phase(PrivateWorkPhase.RETAINED)

    fun suspendDisplay() {
        if (retiring || isTerminal || phase !in setOf("wordsReady", "quizReady") && !quizProtected) return
        if (suspendedRevision == null) {
            suspendedRevision = revision
            suspendedDisplay = if (phase in setOf("wordsReady", "quizReady"))
                WordDisplayRequest(id, generation, revision, if (phase == "quizReady") quizRound else null) else null
        }
    }

    fun matches(request: SetupFlowRequest): Boolean = request.id == id && request.generation == generation

    fun snapshot(): Map<String, Any> = buildMap {
        put("version", 1); put("id", id); put("generation", generation); put("revision", revision); put("phase", phase)
        if (phase == "lockChoice") {
            put("method", when (chosenMethod) {
                WalletCredentialMethod.PIN -> "pin"
                WalletCredentialMethod.PASSWORD -> "password"
            })
            put("useBiometrics", chosenBiometrics); put("biometricName", biometricName)
            put("biometricAvailability", when (biometricAvailability) {
                AndroidVaultBiometrics.Availability.AVAILABLE -> "available"
                AndroidVaultBiometrics.Availability.NOT_ENROLLED -> "notEnrolled"
                AndroidVaultBiometrics.Availability.LOCKED_OUT -> "lockedOut"
                AndroidVaultBiometrics.Availability.UNAVAILABLE -> "unavailable"
                AndroidVaultBiometrics.Availability.NO_HARDWARE -> "noHardware"
            })
        }
        if (phase == SetupBackupPhase.INTRODUCTION.wire) put("biometricNotice", publicNotice)
        if (phase == SetupBackupPhase.QUIZ_READY.wire) {
            put("round", checkNotNull(quizRound)); put("triesLeft", checkNotNull(quizTriesLeft))
        }
        terminalCode?.let { put("code", it) }
        if (isTerminal && quizEnd != null) {
            put("quizEnd", checkNotNull(quizEnd)); put("cleanup", if (quizCleanupCertain) "settled" else "uncertain")
        }
    }

    fun displayFailure(request: WordDisplayRequest): WordDisplayFailure? = when {
        request.id != id || request.generation != generation || retiring || isTerminal -> WordDisplayFailure.STALE_READ
        // Only the exact frame concealed by this cover may drain as interrupted.
        // Foreign and stale requests must not become resumable merely because a cover is held.
        displaySuspended -> if (request.copy(slot = null) == suspendedDisplay) WordDisplayFailure.INACTIVE else WordDisplayFailure.STALE_READ
        phase == SetupBackupPhase.WORDS_READY.wire && request.round != null ||
            phase == SetupBackupPhase.QUIZ_READY.wire && request.round == null -> WordDisplayFailure.INVALID_REQUEST
        request.revision != revision || phase == SetupBackupPhase.QUIZ_READY.wire && request.round != quizRound -> WordDisplayFailure.STALE_READ
        phase !in setOf(SetupBackupPhase.WORDS_READY.wire, SetupBackupPhase.QUIZ_READY.wire) -> WordDisplayFailure.STALE_READ
        else -> null
    }

    fun protectQuizBeforeWordsRelease(request: WordDisplayRequest) {
        check(displayFailure(request) == null && request.round == null && hasTerminationObserver && !quizProtected)
        quizProtected = true
        if (!reportCurrentPhase()) throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    fun wordsReleased(request: WordDisplayRequest) {
        check(quizProtected && request.id == id && request.generation == generation &&
            request.revision == revision && phase == "wordsReady" && !retiring && request.round == null)
        releasedWordsRevision = revision
    }

    fun reserveQuizAnswer(request: WordDisplayRequest) {
        check(displayFailure(request) == null && request.round != null && !quizReadAnswered && !quizAdvancePending)
        quizReadAnswered = true
    }

    fun beginQuizAdvance(request: WordDisplayRequest) {
        check(displayFailure(request) == null && request.round != null && !quizAdvancePending)
        quizAdvancePending = true
    }

    fun endQuizAdvance() { quizAdvancePending = false }

    fun recordQuizFailure(failure: VaultFailureCode?) {
        if (!quizProtected || quizEnd != null) return
        quizEnd = when (failure) {
            VaultFailureCode.CANCELLED -> "cancelled"
            VaultFailureCode.EXPIRED -> "expired"
            VaultFailureCode.INACTIVE, VaultFailureCode.RECOVERY_INTERRUPTED -> "interrupted"
            else -> "unavailable"
        }
    }

    fun recordQuizCleanup(reason: WordDisplayEnd, clean: Boolean) {
        if (!quizProtected && quizEnd == null) return
        val cause = when (reason) {
            WordDisplayEnd.CAPTURE -> "capture"
            WordDisplayEnd.EXPOSURE -> "exposure"
            WordDisplayEnd.EXPIRED -> "expired"
            WordDisplayEnd.CANCELLED -> "cancelled"
            else -> "interrupted"
        }
        if (quizEnd == null || quizEnd !in setOf("capture", "exposure", "expired") && cause in setOf("capture", "exposure", "expired")) quizEnd = cause
        quizCleanupCertain = quizCleanupCertain && clean
    }

    fun continueFlow(request: SetupFlowRequest, completion: (Map<String, Any>) -> Unit) =
        continueFlow(request, completion, {})

    fun continueFlow(request: SetupFlowRequest, completion: (Map<String, Any>) -> Unit,
        admitted: () -> Unit) {
        if (!work.live) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (request.action == "resumeDisplay") {
            val suspended = suspendedRevision ?: throw VaultFailure(VaultFailureCode.CANCELLED)
            val requested = request.revision ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
            if (!matches(request) || requested !in suspended..revision || retiring || isTerminal ||
                actionInFlight || continuation != null || quizAdvancePending ||
                mode != AndroidRecoverySession.Mode.CREATE || phase !in setOf("wordsReady", "quizReady", "backupConfirmed", "backupExhausted"))
                throw VaultFailure(VaultFailureCode.CANCELLED)
            admitted()
            displayAwaitingBorrow = true
            if (phase == "wordsReady") quizProtected = false
            continuation = completion; actionInFlight = true
            phase = "nativeFlow"
            backupAction?.invoke("resumeDisplay") ?: throw VaultFailure(VaultFailureCode.CANCELLED)
            return
        }
        if (credentialRewound) {
            if (!matches(request) || request.revision != revision || phase != "nativeFlow" || retiring ||
                request.action != null || request.method == null ||
                credentialChoices != (request.method to request.useBiometrics))
                throw VaultFailure(VaultFailureCode.CANCELLED)
            if (continuation != null) throw VaultFailure(VaultFailureCode.BUSY)
            admitted()
            continuation = completion
            credentialRewound = false
            revision = Math.addExact(revision, 1)
            resumeCredential?.invoke() ?: throw VaultFailure(VaultFailureCode.CANCELLED)
            return
        }
        requirePublic(request)
        if (actionInFlight || continuation != null) throw VaultFailure(VaultFailureCode.BUSY)
        if (phase == "lockChoice") {
            if (request.action != null) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
            if (request.useBiometrics && biometricAvailability != AndroidVaultBiometrics.Availability.AVAILABLE)
                throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            val method = request.method ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
            admitted()
            credentialChoices = method to request.useBiometrics
            chosenMethod = method
            chosenBiometrics = request.useBiometrics
            credentialConfirmed = false
            continuation = completion
            phase = "nativeFlow"
            revision++
            if (!reportCurrentPhase()) return
            startNative?.invoke(method, request.useBiometrics)
            return
        }
        val public = SetupBackupPhase.entries.singleOrNull { it.wire == phase }
            ?: throw VaultFailure(VaultFailureCode.CANCELLED)
        if (mode != AndroidRecoverySession.Mode.CREATE || public.action == null ||
            request.action != public.action || request.method != null)
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        if (public == SetupBackupPhase.WORDS_READY) {
            if (releasedWordsRevision != revision || !quizProtected || !hasTerminationObserver)
                throw VaultFailure(VaultFailureCode.CANCELLED)
            releasedWordsRevision = null
        }
        admitted()
        continuation = completion
        actionInFlight = true
        if (public != SetupBackupPhase.CONFIRMED) {
            phase = "nativeFlow"
            revision++
        }
        if (!reportCurrentPhase()) return
        backupAction?.invoke(checkNotNull(public.action))
    }

    /** Candidate-only Confirm revoke retains this parent's security checkpoint and consent. */
    fun rewindCredential() {
        requireCredentialCheckpoint()
        credentialRewound = true
        revision = Math.addExact(revision, 1)
        val callback = continuation
        continuation = null
        callback?.invoke(mapOf("version" to 1, "id" to id, "generation" to generation,
            "revision" to revision, "status" to "rewound"))
    }

    /** Call only after the cancelled credential check/grant actually drains. */
    fun returnToSetupChoice() {
        requireCredentialCheckpoint()
        phase = "lockChoice"
        revision = Math.addExact(revision, 1)
        credentialChoices = null
        credentialRewound = false
        credentialConfirmed = false
        val callback = continuation
        continuation = null
        callback?.invoke(snapshot())
    }

    private fun requireCredentialCheckpoint() {
        if (retiring || isTerminal || phase != "nativeFlow" || continuation == null ||
            credentialChoices == null || credentialRewound || credentialConfirmed || actionInFlight)
            throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    fun credentialAccepted() {
        requireCredentialCheckpoint()
        credentialConfirmed = true
    }

    /** Called only after the native presenter proved concealment and exact detachment. */
    fun publishPublic(next: SetupBackupPhase, biometricLater: Boolean = false,
        round: Int? = null, triesLeft: Int? = null,
        beforeReply: (Map<String, Any>) -> Unit = {}) {
        if (retiring || isTerminal) return
        if (phase != "nativeFlow" && !(phase == SetupBackupPhase.QUIZ_READY.wire && quizAdvancePending) &&
            !(phase == SetupBackupPhase.CONFIRMED.wire && actionInFlight && next == SetupBackupPhase.SAVING))
            throw VaultFailure(VaultFailureCode.CANCELLED)
        if ((mode == AndroidRecoverySession.Mode.RESTORE) != (next == SetupBackupPhase.RESTORE_INPUT))
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        if (next == SetupBackupPhase.QUIZ_READY) {
            require(quizProtected && round != null && round in 1..24 && triesLeft != null && triesLeft in 1..3)
            quizRound = round; quizTriesLeft = triesLeft; quizReadAnswered = false
        }
        phase = next.wire
        suspendedRevision = null
        suspendedDisplay = null
        revision = Math.addExact(revision, 1)
        if (next in setOf(SetupBackupPhase.CONFIRMED, SetupBackupPhase.EXHAUSTED)) quizProtected = false
        publicNotice = if (biometricLater) "later" else "none"
        actionInFlight = false
        if (next == SetupBackupPhase.SAVING) savingRevision = revision
        if (!reportCurrentPhase()) return
        val callback = continuation
        beforeReply(snapshot())
        continuation = null
        callback?.invoke(snapshot())
    }

    fun awaitCompletion(request: SetupFlowRequest, completion: (Map<String, Any>) -> Unit) {
        if (!matches(request) || request.revision != savingRevision || !isSaving)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        if (completionWaiter != null) throw VaultFailure(VaultFailureCode.BUSY)
        completionWaiter = completion
    }

    /** One exact-owner observation, including idle public frames; no action authority. */
    fun awaitTermination(request: SetupFlowRequest, completion: (Map<String, Any>) -> Unit) {
        if (!matches(request)) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (isTerminal) { completion(snapshot()); return }
        if (terminationWaiter != null) throw VaultFailure(VaultFailureCode.BUSY)
        terminationWaiter = completion
    }

    fun cancel(reason: VaultFailureCode, completion: ((Map<String, Any>) -> Unit)? = null) {
        if (isTerminal) { completion?.invoke(snapshot()); return }
        if (cancellationReason == null || reason != VaultFailureCode.CANCELLED) cancellationReason = reason
        recordQuizFailure(reason)
        completion?.let(waiters::add)
        if (retiring) return
        retiring = true
        cancelNative?.invoke(reason)
    }

    fun finish(outcome: Result<Unit>, publish: (Map<String, Any>) -> Unit = {}): Map<String, Any> {
        if (isTerminal) return snapshot()
        val failure = (outcome.exceptionOrNull() as? VaultFailure)?.code
        if (quizProtected || quizEnd != null) {
            recordQuizFailure(failure)
            quizCleanupCertain = quizCleanupCertain && failure != VaultFailureCode.STORAGE
        }
        quizProtected = false; quizAdvancePending = false; releasedWordsRevision = null
        phase = when ((outcome.exceptionOrNull() as? VaultFailure)?.code) {
            null -> if (outcome.isSuccess) "completed" else "failed"
            VaultFailureCode.CANCELLED -> "cancelled"
            VaultFailureCode.BACKUP_EXHAUSTED -> "cancelledAfterBackupExhaustion"
            else -> "failed"
        }
        if (phase == "failed") {
            val code = (outcome.exceptionOrNull() as? VaultFailure)?.code
            terminalCode = if (code in allowedFailures) "vault_${code!!.name.lowercase(java.util.Locale.ROOT)}"
                else "vault_native"
            if (quizEnd != null) terminalCode = when (quizEnd) {
                "capture" -> "vault_screen_capture_active"
                "exposure" -> "vault_recovery_screenshot_exposure"
                "expired" -> "vault_expired"
                "unavailable" -> "vault_unavailable"
                "interrupted" -> "vault_recovery_interrupted"
                else -> terminalCode
            }
        }
        revision++
        startNative = null; cancelNative = null; backupAction = null; resumeCredential = null
        credentialChoices = null; credentialRewound = false
        val value = snapshot()
        val callbacks = waiters.toList() + listOfNotNull(continuation, completionWaiter, terminationWaiter)
        waiters.clear()
        continuation = null
        completionWaiter = null
        terminationWaiter = null
        publish(value)
        callbacks.forEach { callback -> runCatching { callback(value) } }
        return value
    }

    private fun requirePublic(request: SetupFlowRequest) {
        if (!matches(request) || request.revision != revision || !isPublic || retiring)
            throw VaultFailure(VaultFailureCode.CANCELLED)
    }

    companion object {
        private val generations = AtomicLong()
        private val allowedFailures = setOf(VaultFailureCode.INACTIVE, VaultFailureCode.BUSY,
            VaultFailureCode.EXPIRED, VaultFailureCode.DENIED, VaultFailureCode.UNAVAILABLE,
            VaultFailureCode.ALREADY_EXISTS, VaultFailureCode.MISSING, VaultFailureCode.CORRUPT,
            VaultFailureCode.STORAGE, VaultFailureCode.NATIVE, VaultFailureCode.WALLET_FULL,
            VaultFailureCode.RECOVERY_INTERRUPTED)
    }
}
