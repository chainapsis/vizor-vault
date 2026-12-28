package com.keplr.vizor.vault
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicLong
// ADVANCE_WORDS and erase advance Rust while Flutter still owns the last displayed revision.
internal fun SetupFlowRequest.matchesBackupRevision(current: Long, released: Long?, flags: Int) =
    revision == current || (action == "beginQuiz" && released != null &&
        revision == released && flags and SetupFlag.WORDS_RELEASED != 0)

internal fun WordDisplayRequest.finishedQuiz(revision: Long) =
    copy(revision = revision, round = null, slot = null)

private fun LifecycleResult.setupReply() =
    if (status == VaultStatusCode.INVALID_INPUT && reply == SetupOutcome.INVALID_REQUEST) reply
    else ownerReply(SetupOutcome.STORAGE)

internal fun LifecycleResult.setupDisplayFailure(fallback: WordDisplayFailure) =
    when (setupReply()) {
        SetupOutcome.STORAGE, SetupOutcome.CLEANUP_UNCERTAIN -> WordDisplayFailure.CLEANUP_UNCERTAIN
        else -> fallback
    }

internal class SetupFlowRelay( private val activity: MainActivity, private val host: AndroidSetupSession.Host, val id: String, val generation: Long, val mode: RecoveryMode, val profile: AndroidVaultProfile, val scope: NativeScope, val work: PrivateWorkRegistration, private val backend: SetupOwnerBackend = RustSetupOwnerBackend { it }, private val credentialBackend: CredentialChildBackend = RustCredentialChildBackend { it }, ) { val ticket: Long get() = work.ticket
    private val main = Handler(Looper.getMainLooper())
    private val dictionary: List<String> = consumeRecoveryDictionary(NativeBridge.vaultDictionary())
    private var snapshot: NativeSetupSnapshot? = null
    private val publicRevision get() = snapshot?.publicRevision?.toLong() ?: 0L
    private val publicPhase get() = phaseWire(snapshot?.publicPhase)
    private var chosenMethod = WalletCredentialMethod.PIN
    private var chosenBiometrics = false
    private var displayRequest: WordDisplayRequest? = null
    private var displayAwaitRequest: WordDisplayRequest? = null
    private var displayObserver: ((WordDisplayReply) -> Unit)? = null
    private var displayTerminal: WordDisplayReply.Ended? = null
    private var displayDelivered = false
    private var displayConsumed = false
    private var quizAnswered = false
    private var pendingConsume: ((WordDisplayReply) -> Unit)? = null
    private var pendingAdvance: ((WordDisplayReply) -> Unit)? = null
    private var pendingAdvanceKind = 0
    private var pendingAdvanceRequest: WordDisplayRequest? = null
    private var wordBuffer: ByteArray? = null
    private var wordBufferQuiz = false
    private var workInFlight = false
    private var eraseInFlight = false
    private var eraseFailed = false
    private var retireInFlight = false
    private var retired = false
    private val relay = RustOwnerRelay<NativeSetupSnapshot>(
        SetupOutcome.STORAGE, SetupOutcome.CLEANUP_UNCERTAIN, host::custodyMarkFault,
        { host.applyNativeResult(it) },
    )
    private var credentialAdmission: CredentialOperationAdmission? = null
    private var credentialChild: SetupCredentialChild? = null
    private var credentialChildTerminalHandled = false
    private var biometricEnrollment: AndroidVaultBiometrics.PendingEnrollment? = null
    private var biometricBound = false
    private var biometricAttempted = false
    private var saveStore: AndroidMultiWalletStore? = null
    private var terminalPublished = false
    private var terminalMap: Map<String, Any>? = null
    private var acceptedSave = false
    private var restoreInputOperation: String? = null
    private var releasedWordsRevision: Long? = null
    private var suspendedRevision: Long? = null
    private var suspendedRustRevision: Int? = null
    private val terminationWaiters = mutableListOf<(Map<String, Any>) -> Unit>()
    private val completionWaiters = mutableListOf<(Map<String, Any>) -> Unit>()
    private val cancelWaiters = mutableListOf<(Map<String, Any>) -> Unit>()
    private val actionWaiters = mutableListOf<(Map<String, Any>) -> Unit>()
    private val credentialEffects = object : SetupCredentialEffects { override fun now(): Long = SystemClock.elapsedRealtime()
        override fun facts(): Int = host.credentialFacts()
        override fun clock(): ByteArray = host.credentialClock()
        override fun worker(block: () -> Unit) = AndroidSetupWork.execute(block)
        override fun main(block: () -> Unit) { if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block) }
        override fun apply(result: LifecycleResult): LifecycleResult {
            val outcome = result.credentialOutcomeOrStorage()
            if (outcome == CredentialOutcome.STORAGE || outcome == CredentialOutcome.CLEANUP_UNCERTAIN)
                host.custodyMarkFault()
            return host.applyNativeResult(result)
        }
        override fun readRoot(profile: AndroidVaultProfile?): ByteArray = host.credentialReadRoot(profile)
        override fun schedule(delayMs: Long, block: () -> Unit): AutoCloseable = host.credentialSchedule(delayMs, block)
        override fun wake() = host.credentialWake() }
    val isTerminal: Boolean
        get() = retired || snapshot?.let { it.phase in setOf(SetupPhase.COMPLETED, SetupPhase.CANCELLED, SetupPhase.CANCELLED_AFTER_BACKUP_EXHAUSTION, SetupPhase.FAILED) } == true
    val isSaving: Boolean get() = phaseWire(snapshot?.phase) == "saving"
    val displaySuspended: Boolean get() = snapshot?.flags?.and(SetupFlag.SUSPENDED) != 0
    val quizDisplayActive: Boolean
        get() = phaseWire(snapshot?.phase) == "quizReady" && !displayTerminalDelivered()
    val savingRevision: Long? get() = snapshot?.savingRevision?.toLong()?.takeIf { it > 0 }
    val acceptedCreateSave: Boolean get() = mode == RecoveryMode.CREATE && acceptedSave
    val hasCredentialAuthorization: Boolean
        get() = !retired && credentialAdmission == null && credentialChild == null && snapshot()["phase"] in setOf("backupIntroduction", "restoreInput", "wordsReady", "quizReady", "backupExhausted", "backupConfirmed", "saving")
    val restoreInputActive: Boolean
        get() = !retired && credentialAdmission == null && snapshot()["phase"] == SetupBackupPhase.RESTORE_INPUT.wire
    val isPubliclyDetached: Boolean
        get() = !retired && credentialAdmission == null && credentialChild == null && !isTerminal
    fun matches(request: SetupFlowRequest): Boolean = request.id == id && request.generation == generation
    private fun apply(result: LifecycleResult): LifecycleResult {
        if (result.setupReply() == SetupOutcome.INVALID_REQUEST) host.applyNativeResult(result)
        else relay.apply(result)
        return result
    }
    private fun refresh(): NativeSetupSnapshot {
        if (snapshotLost) return requireNotNull(snapshot)
        val next = readSetupSnapshot(ticket) { backend.snapshot(ticket) }
        if (next == null) {
            // Local failure receipt only. No action, revision or display permission is invented.
            val failure = NativeSetupSnapshot(ticket, SetupPhase.FAILED, 0, 0, SetupOutcome.STORAGE,
                modeValue(), 0, 0, 0, 0, 0, 2, SetupRefusal.STORAGE, 0, 0, 0,
                publicRevision = snapshot?.publicRevision ?: 0)
            terminalMap = failedSetupReceipt(id, generation, failure, snapshot ?: failure)
            snapshot = failure
            snapshotLost = true
            relay.observe(SetupOutcome.STORAGE)
            if (!retireInFlight && !retired) {
                retireInFlight = true
                prepareNativeRetire()
                runCatching { host.setupLifecycleEvent(LifecycleEvent.SETUP_FLOW_END, ticket,
                    host.setupFacts() or AdmissionFact.CLEANUP_FAULT) }
                host.finishScope(scope, false) { finalizeRetire(false, failure) }
            }
            return failure
        }
        snapshot = next
        observeSnapshot()
        return next
    }
    private var snapshotLost = false
    private fun modeValue() = if (mode == RecoveryMode.CREATE) SetupMode.CREATE else SetupMode.RESTORE
    private fun observeSnapshot() { val snap = snapshot ?: return
        if (snap.publicPhase == SetupPhase.SAVING && mode == RecoveryMode.CREATE) acceptedSave = true }
    private fun isTerminalPhase(phase: Int) = phase in setOf(SetupPhase.COMPLETED, SetupPhase.CANCELLED, SetupPhase.CANCELLED_AFTER_BACKUP_EXHAUSTION, SetupPhase.FAILED)
    private fun phaseWire(phase: Int?): String = when (phase) { SetupPhase.CHOICE -> "lockChoice"
        SetupPhase.CREDENTIAL -> "nativeFlow"
        SetupPhase.INTRODUCTION -> "backupIntroduction"
        SetupPhase.WORDS_READY -> "wordsReady"
        SetupPhase.QUIZ_READY -> "quizReady"
        SetupPhase.EXHAUSTED -> "backupExhausted"
        SetupPhase.CONFIRMED -> "backupConfirmed"
        SetupPhase.SAVING -> "saving"
        SetupPhase.RESTORE_INPUT -> "restoreInput"
        SetupPhase.COMPLETED -> "completed"
        SetupPhase.CANCELLED -> "cancelled"
        SetupPhase.CANCELLED_AFTER_BACKUP_EXHAUSTION -> "cancelledAfterBackupExhaustion"
        SetupPhase.FAILED -> "failed" else -> "failed" }
    private fun terminalCode(snap: NativeSetupSnapshot): String = when (snap.outcome) { SetupOutcome.STORAGE, SetupOutcome.CLEANUP_UNCERTAIN -> "vault_storage"
        SetupOutcome.EXPIRED -> "vault_expired"
        SetupOutcome.INACTIVE -> if (snap.quizEnd == SetupCause.INTERRUPTED) "vault_recovery_interrupted" else "vault_inactive"
        SetupOutcome.UNAVAILABLE -> "vault_unavailable"
        SetupOutcome.BUSY -> "vault_busy"
        SetupOutcome.DENIED -> "vault_denied"
        SetupOutcome.INTERRUPTED -> "vault_recovery_interrupted"
        SetupOutcome.SCREEN_CAPTURE -> "vault_screen_capture_active"
        SetupOutcome.SCREENSHOT_EXPOSURE -> "vault_recovery_screenshot_exposure"
        SetupOutcome.STALE, SetupOutcome.INVALID_REQUEST, SetupOutcome.ABSENT, SetupOutcome.CLOSED, SetupOutcome.INVALID_WORDS -> "vault_storage" else -> when (snap.refusal) { SetupRefusal.EXPIRED -> "vault_expired"
            SetupRefusal.INACTIVE -> "vault_inactive"
            SetupRefusal.UNAVAILABLE -> "vault_unavailable"
            SetupRefusal.DENIED -> "vault_denied"
            SetupRefusal.SCREEN_CAPTURE -> "vault_screen_capture_active"
            SetupRefusal.SCREENSHOT_EXPOSURE -> "vault_recovery_screenshot_exposure"
            SetupRefusal.STORAGE -> "vault_storage" else -> "vault_native" } }
    private fun terminalResult(map: Map<String, Any>): Result<Unit> = when (map["phase"]) { "completed" -> Result.success(Unit)
        "cancelled" -> Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
        "cancelledAfterBackupExhaustion" -> Result.failure(VaultFailure(VaultFailureCode.BACKUP_EXHAUSTED)) else -> Result.failure(VaultFailure(when (map["code"]) { "vault_expired" -> VaultFailureCode.EXPIRED
            "vault_inactive", "vault_recovery_interrupted" -> VaultFailureCode.RECOVERY_INTERRUPTED
            "vault_unavailable" -> VaultFailureCode.UNAVAILABLE
            "vault_busy" -> VaultFailureCode.BUSY
            "vault_denied" -> VaultFailureCode.DENIED
            "vault_screen_capture_active" -> VaultFailureCode.SCREEN_CAPTURE_ACTIVE
            "vault_recovery_screenshot_exposure" -> VaultFailureCode.RECOVERY_SCREENSHOT_EXPOSURE else -> VaultFailureCode.STORAGE
        })) }
    fun snapshot(): Map<String, Any> = terminalMap ?: publicMap(refresh())
    private fun publicMap(snap: NativeSetupSnapshot): Map<String, Any> = terminalMap ?: buildMap { val phase = phaseWire(snap.publicPhase)
        put("version", 1); put("id", id); put("generation", generation); put("revision", snap.publicRevision.toLong())
        put("phase", phase)
        when (phase) { "lockChoice" -> { put("method", if (snap.method == SetupMethod.PASSWORD) "password" else "pin")
                put("useBiometrics", chosenBiometrics)
                put("biometricName", activity.setupBiometricName())
                put("biometricAvailability", when (activity.setupBiometricAvailability()) { AndroidVaultBiometrics.Availability.AVAILABLE -> "available"
                    AndroidVaultBiometrics.Availability.NOT_ENROLLED -> "notEnrolled"
                    AndroidVaultBiometrics.Availability.LOCKED_OUT -> "lockedOut"
                    AndroidVaultBiometrics.Availability.UNAVAILABLE -> "unavailable"
                    AndroidVaultBiometrics.Availability.NO_HARDWARE -> "noHardware"
                }) }
            "quizReady" -> { put("round", snap.round.coerceIn(1, 24))
                put("triesLeft", snap.triesLeft.coerceIn(1, 3)) }
            "failed" -> put("code", terminalCode(snap)) }
        if ((phase == "failed" || phase == "cancelled") && snap.quizEnd != SetupCause.NONE) { quizEndWire(snap.quizEnd)?.let { put("quizEnd", it)
                put("cleanup", if (snap.cleanup == 2) "uncertain" else "settled") } } }
    fun begin(result: MethodChannel.Result) { if (!host.isForeground || host.credentialFlutterEngine == null) { scopeFailure(result, VaultFailureCode.INACTIVE); return }
        val started = try { backend.begin(ticket, if (mode == RecoveryMode.CREATE) SetupMode.CREATE else SetupMode.RESTORE, SystemClock.elapsedRealtime(), host.setupFacts())
        } catch (_: Exception) { LifecycleResult.lost }
        apply(started)
        if (started.status != VaultStatusCode.OK || started.reply != SetupOutcome.NONE) { val code = when (started.setupReply()) { SetupOutcome.STORAGE, SetupOutcome.CLEANUP_UNCERTAIN -> VaultFailureCode.STORAGE
                SetupOutcome.INACTIVE -> VaultFailureCode.INACTIVE
                SetupOutcome.UNAVAILABLE -> VaultFailureCode.UNAVAILABLE
                SetupOutcome.BUSY -> VaultFailureCode.BUSY
                SetupOutcome.STALE -> VaultFailureCode.CANCELLED
                SetupOutcome.INVALID_REQUEST -> VaultFailureCode.INVALID_INPUT else -> VaultFailureCode.NATIVE }
            retireRefusedScope(code)
            scopeFailure(result, code); return }
        refresh()
        processSnapshot()
        result.success(publicMap(snapshot ?: refresh())) }
    private fun retireRefusedScope(code: VaultFailureCode) {
        retired = true; retireInFlight = false
        if (host.setupFlow === this) host.setupFlow = null
        if (host.setupScope === scope) host.setupScope = null
        host.finishScope(scope, code != VaultFailureCode.STORAGE)
    }
    private fun scopeFailure(result: MethodChannel.Result, code: VaultFailureCode) { result.error(androidVaultChannelCode(code), "Setup is unavailable now.", null) }
    fun continueFlow(request: SetupFlowRequest, result: MethodChannel.Result) { val admission = result as? CredentialOperationAdmission
        if (admission == null) { scopeFailure(result, VaultFailureCode.UNAVAILABLE); return }
        try { if (!matches(request)) { result.error("vault_cancelled", "Setup is no longer current.", null); return }
            if (request.action == "resumeDisplay") { continueResumeDisplay(request, admission); return }
            if (request.method != null) { continueCredential(request, admission); return }
            continueBackup(request, actionCommand(request), admission)
        } catch (error: Exception) { val code = (error as? VaultFailure)?.code ?: AndroidVaultStore.failureCode(error)
            result.error(androidVaultChannelCode(code), "Setup action was refused.", null) } }
    private fun actionCommand(request: SetupFlowRequest): Pair<String, Int> = when (request.action) { "revealWords" -> "revealWords" to SetupCommand.REVEAL_WORDS
        "showWordsAgain" -> "showWordsAgain" to SetupCommand.SHOW_WORDS_AGAIN
        "beginQuiz" -> "beginQuiz" to SetupCommand.BEGIN_QUIZ
        "save" -> "save" to SetupCommand.SAVE else -> throw VaultFailure(VaultFailureCode.INVALID_INPUT) }
    private fun requirePublicRequest(request: SetupFlowRequest): NativeSetupSnapshot { if (!matches(request)) throw VaultFailure(VaultFailureCode.CANCELLED)
        val snap = refresh()
        if (!request.matchesBackupRevision(snap.publicRevision.toLong(), releasedWordsRevision, snap.flags)) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (isTerminalPhase(snap.phase) || publicPhase == "nativeFlow") throw VaultFailure(VaultFailureCode.CANCELLED)
        return snap }
    private fun requireInteractive() { if (!host.isForeground || host.credentialFlutterEngine == null || !scope.owner.isCurrent || activity.isDestroyed || activity.isFinishing) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (!host.nativeWindowFocused || host.appPrivacyCover.held) throw VaultFailure(VaultFailureCode.INACTIVE) }
    private fun continueResumeDisplay(request: SetupFlowRequest, admission: CredentialOperationAdmission) { val snap = refresh()
        if (!matches(request) || snap.mode != SetupMode.CREATE) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        if (!host.isForeground || host.credentialFlutterEngine == null || !scope.owner.isCurrent || activity.isDestroyed || activity.isFinishing || !host.nativeWindowFocused || host.appPrivacyCover.held)
            throw VaultFailure(VaultFailureCode.INACTIVE)
        val requestedPublic = request.revision ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val suspendedPublic = suspendedRevision
        val suspendedRust = suspendedRustRevision
        if (suspendedPublic == null || suspendedRust == null || requestedPublic !in suspendedPublic..publicRevision)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        val requestedRust = when (requestedPublic) { suspendedPublic -> suspendedRust else -> throw VaultFailure(VaultFailureCode.CANCELLED) }
        if (displayTerminal == null && host.wordCoverHeld) { throw VaultFailure(VaultFailureCode.INACTIVE) }
        val result = backend.action(ticket, SetupCommand.RESUME_DISPLAY, requestedRust, 0L, SystemClock.elapsedRealtime(), host.setupFacts())
        if (result.setupReply() != SetupOutcome.NONE) { apply(result)
            throw VaultFailure(replyFailure(result.setupReply())) }
        resetDisplayForNewFrame()
        suspendedRevision = null
        suspendedRustRevision = null
        apply(result)
        refresh()
        processSnapshot()
        admission.success(publicMap(snapshot ?: refresh())) }
    private fun continueBackup(request: SetupFlowRequest, action: Pair<String, Int>, admission: CredentialOperationAdmission) { requireInteractive()
        if (request.action != action.first) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val snap = requirePublicRequest(request)
        if ((snap.flags and SetupFlag.SUSPENDED) != 0) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (action.first == "beginQuiz" && (snap.flags and SetupFlag.WORDS_RELEASED) == 0)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        if (snap.mode != SetupMode.CREATE || (snap.permittedActions and (1 shl action.second)) == 0)
            throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val result = apply(backend.action(ticket, action.second, snap.revision, 0, SystemClock.elapsedRealtime(), host.setupFacts()))
        if (result.setupReply() != SetupOutcome.NONE) throw VaultFailure(replyFailure(result.setupReply()))
        releasedWordsRevision = null
        if (action.first == "save") acceptedSave = mode == RecoveryMode.CREATE
        if (action.first == "revealWords" || action.first == "showWordsAgain" || action.first == "beginQuiz") { resetDisplayForNewFrame() }
        val admitted = refresh()
        // SAVE_PREPARE may advance the owner again during the drain.
        val saving = if (action.first == "save") publicMap(admitted) else null
        processSnapshot()
        admission.success(terminalMap ?: saving ?: publicMap(snapshot ?: refresh()))
    }
    private var rewindPending = false
    private fun continueCredential(request: SetupFlowRequest, admission: CredentialOperationAdmission) { if (request.revision != publicRevision) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (!host.isForeground || host.credentialFlutterEngine == null || !scope.owner.isCurrent || activity.isDestroyed || activity.isFinishing) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (!host.nativeWindowFocused || host.appPrivacyCover.held) throw VaultFailure(VaultFailureCode.INACTIVE)
        val method = request.method ?: throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        if (rewindPending) { val child = admission.admitSetup(
                { host.setupFlow === this && scope.owner.isCurrent && host.credentialFlutterEngine != null }, { cancelFromCredentialParent() }, )
            credentialAdmission = admission
            credentialChild = child
            credentialChildTerminalHandled = false
            chosenMethod = method
            chosenBiometrics = request.useBiometrics
            val methodWire = if (method == WalletCredentialMethod.PIN) SetupMethod.PIN else SetupMethod.PASSWORD
            val params = ((methodWire - 1) and 0x3) or (if (request.useBiometrics) 0x4 else 0)
            child.beginOnly(ticket, method, profile)
            try { val snap = refresh()
                val back = apply(backend.action(ticket, SetupCommand.BACK, snap.revision, 0, SystemClock.elapsedRealtime(), host.setupFacts()))
                if (back.setupReply() != SetupOutcome.REWOUND) throw VaultFailure(replyFailure(back.setupReply()))
                val afterBack = refresh()
                val chosen = apply(backend.action(ticket, SetupCommand.CHOOSE_METHOD, afterBack.revision, child.ticket, SystemClock.elapsedRealtime(), host.setupFacts() or (params shl 17)))
                if (chosen.setupReply() != SetupOutcome.NONE) throw VaultFailure(replyFailure(chosen.setupReply()))
                rewindPending = false
                child.attach(rewind = { onCredentialRewind(child) }, terminal = { onCredentialTerminal(child) })
                refresh()
                child.nativeChanged()
                processSnapshot()
            } catch (error: Exception) { credentialAdmission = null; credentialChild = null
                runCatching { child.cancelForFailure() }
                throw error }
            return }
        val snap = refresh()
        val choicePhase = snap.phase == SetupPhase.CHOICE || (snap.phase == SetupPhase.CREDENTIAL && (snap.flags and SetupFlag.CREDENTIAL_REWOUND) != 0)
        if (!choicePhase) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (snap.phase == SetupPhase.CREDENTIAL && (snap.method != 0) && ((snap.method == SetupMethod.PASSWORD && method != WalletCredentialMethod.PASSWORD) || (snap.method == SetupMethod.PIN && method != WalletCredentialMethod.PIN))) { throw VaultFailure(VaultFailureCode.INVALID_INPUT) }
        val child = admission.admitSetup(
            { host.setupFlow === this && scope.owner.isCurrent && host.credentialFlutterEngine != null }, { cancelFromCredentialParent() }, )
        credentialAdmission = admission
        credentialChild = child
        credentialChildTerminalHandled = false
        chosenMethod = method
        chosenBiometrics = request.useBiometrics
        val methodWire = if (method == WalletCredentialMethod.PIN) SetupMethod.PIN else SetupMethod.PASSWORD
        val params = ((methodWire - 1) and 0x3) or (if (request.useBiometrics) 0x4 else 0)
        val result = apply(backend.action(ticket, SetupCommand.CHOOSE_METHOD, snap.revision, child.ticket, SystemClock.elapsedRealtime(), host.setupFacts() or (params shl 17)))
        if (result.setupReply() != SetupOutcome.NONE) { credentialAdmission = null; credentialChild = null
            admission.error(androidVaultChannelCode(replyFailure(result.setupReply())), "Setup credential was refused.", null)
            return }
        refresh()
        child.start(ticket, method, profile, rewind = { onCredentialRewind(child) }, terminal = { onCredentialTerminal(child) })
        processSnapshot() }
    private fun cancelFromCredentialParent() { processSnapshot() }
    private fun replyFailure(reply: Int): VaultFailureCode = when (reply) { SetupOutcome.STORAGE, SetupOutcome.CLEANUP_UNCERTAIN -> VaultFailureCode.STORAGE
        SetupOutcome.EXPIRED -> VaultFailureCode.EXPIRED
        SetupOutcome.INACTIVE, SetupOutcome.INTERRUPTED -> VaultFailureCode.INACTIVE
        SetupOutcome.UNAVAILABLE -> VaultFailureCode.UNAVAILABLE
        SetupOutcome.BUSY -> VaultFailureCode.BUSY
        SetupOutcome.STALE, SetupOutcome.ABSENT, SetupOutcome.CANCELLED -> VaultFailureCode.CANCELLED
        SetupOutcome.DENIED -> VaultFailureCode.DENIED
        SetupOutcome.INVALID_REQUEST, SetupOutcome.INVALID_WORDS -> VaultFailureCode.INVALID_INPUT
        SetupOutcome.SCREEN_CAPTURE -> VaultFailureCode.SCREEN_CAPTURE_ACTIVE
        SetupOutcome.SCREENSHOT_EXPOSURE -> VaultFailureCode.RECOVERY_SCREENSHOT_EXPOSURE else -> VaultFailureCode.NATIVE }
    private fun onCredentialRewind(child: SetupCredentialChild) { if (child !== credentialChild) return
        val admission = credentialAdmission
        credentialAdmission = null; credentialChild = null
        rewindPending = true
        refresh()
        val rewound = mapOf("version" to 1, "id" to id, "generation" to generation, "revision" to publicRevision, "status" to "rewound")
        admission?.success(rewound) }
    private fun onCredentialTerminal(child: SetupCredentialChild) { if (child !== credentialChild || credentialChildTerminalHandled) return
        credentialChildTerminalHandled = true
        var snap = refresh()
        if (snap.phase == SetupPhase.CREDENTIAL && !isTerminalPhase(snap.phase)) { val cancelled = backend.action(ticket, SetupCommand.CANCEL, snap.revision, 0, SystemClock.elapsedRealtime(), host.setupFacts())
            apply(cancelled)
            snap = refresh() }
        if (snap.phase == SetupPhase.INTRODUCTION || snap.phase == SetupPhase.RESTORE_INPUT) { if ((snap.flags and SetupFlag.BIOMETRICS) != 0 && !biometricAttempted) { startSetupBiometric()
            } else finishCredentialAdmission()
        } else { finishCredentialAdmission() } }
    private fun startSetupBiometric() { biometricAttempted = true
        try { AndroidVaultBiometrics.beginEnrollment(activity, chosenMethod, setupPromptError = {}) { outcome, enrollment -> main.post { if (disposed() || isTerminal) { runCatching { enrollment?.close() }
                        return@post }
                    if (outcome == AndroidVaultBiometrics.Outcome.SUCCESS && enrollment != null) { biometricEnrollment?.let { runCatching { it.close() } }
                        biometricEnrollment = enrollment
                        finishCredentialAdmission()
                    } else { runCatching { enrollment?.close() }
                        if (outcome == AndroidVaultBiometrics.Outcome.STORAGE) { host.custodyMarkFault()
                            credentialAdmission?.error("vault_storage", "Biometric setup failed.", null)
                            credentialAdmission = null; credentialChild = null
                        } else { finishCredentialAdmission() } } } }
        } catch (_: Exception) { host.custodyMarkFault()
            credentialAdmission?.error("vault_storage", "Biometric setup failed.", null)
            credentialAdmission = null; credentialChild = null } }
    private fun finishCredentialAdmission() { val admission = credentialAdmission
        credentialAdmission = null
        credentialChild = null
        if (admission == null) return
        refresh()
        processSnapshot()
        val map = publicMap(snapshot ?: refresh())
        admission.success(map) }
    private fun disposed() = retired
    fun onNativeChanged() = processSnapshot()
    private fun processSnapshot() {
        relay.drain(
            active = { !retired && !eraseFailed && !snapshotLost },
            snapshot = ::refresh,
            deferDirty = { main.post { processSnapshot() } },
        ) { first ->
            var snap = first
            for (round in 1..64) {
                relay.observe(snap.outcome)
                if (isTerminalPhase(snap.phase) && snap.retryDelayMs > 0) break
                if (isTerminalPhase(snap.phase)) publishTerminalIfReady(snap)
                when {
                    snap.action and SetupAction.PROMPT != 0 -> apply(backend.ack(ticket, snap.revision))
                    snap.action and SetupAction.WORK != 0 -> {
                        if (!workInFlight) launchWork(snap)
                        break
                    }
                    snap.action and SetupAction.SECRET_ERASE != 0 -> {
                        if (eraseInFlight) break
                        eraseInFlight = true
                        try { if (!handleErase(snap)) return@drain } finally { eraseInFlight = false }
                    }
                    snap.action and SetupAction.RETIRE != 0 -> {
                        if (!retireInFlight && !retired) {
                            retireInFlight = true
                            handleRetire(snap)
                        }
                        break
                    }
                    else -> break
                }
                snap = refresh()
            }
            resolvePendingDisplay()
        }
    }
    private fun launchWork(snap: NativeSetupSnapshot) { if (workInFlight) return
        workInFlight = true
        val expectedRevision = snap.revision
        AndroidSetupWork.execute { var outcome: WorkOutcome? = null
            try { val nativeWork = backend.work(ticket)
                nativeWork.use { val kind = it.work
                    val revision = it.revision
                    val status = it.status
                    outcome = when { status != VaultStatusCode.OK -> WorkOutcome(kind, revision, SetupWorkResult.FAILED, ByteArray(0))
                        kind == SetupWork.DRAFT_WORDS || kind == SetupWork.QUIZ_CHOICES -> WorkOutcome(kind, revision, SetupWorkResult.OK, it.bytes.copyOf()) else -> executeSaveWork(kind, revision, it.bytes) }
                    if (kind == SetupWork.DRAFT_WORDS || kind == SetupWork.QUIZ_CHOICES) {
                    } }
            } catch (_: Exception) { outcome = WorkOutcome(SetupWork.NONE, expectedRevision, SetupWorkResult.STORAGE, ByteArray(0)) }
            val finished = outcome ?: WorkOutcome(SetupWork.NONE, expectedRevision, SetupWorkResult.STORAGE, ByteArray(0))
            main.post { workInFlight = false
                if (retired) finished.bytes.fill(0)
                else if (finished.kind != SetupWork.NONE) completeWork(finished)
                else {
                    finished.bytes.fill(0)
                    val current = refresh()
                    if (current.revision != expectedRevision || current.action and SetupAction.WORK == 0) {
                        processSnapshot()
                    } else {
                        // There is no matching work kind to acknowledge.
                        host.custodyMarkFault()
                        flowEnd()
                    }
                } } } }
    private fun completeWork(outcome: WorkOutcome) { val kind = outcome.kind
        if (kind == SetupWork.DRAFT_WORDS || kind == SetupWork.QUIZ_CHOICES) { if (outcome.status == SetupWorkResult.OK) { wipeWordBuffer()
                wordBuffer = outcome.bytes
                wordBufferQuiz = kind == SetupWork.QUIZ_CHOICES
                val done = apply(backend.workDone(ticket, kind, SetupWorkResult.OK, outcome.revision, ByteArray(0), SystemClock.elapsedRealtime()))
            } else { outcome.bytes.fill(0)
                apply(backend.workDone(ticket, kind, outcome.status, outcome.revision, ByteArray(0), SystemClock.elapsedRealtime())) }
        } else { if (outcome.commitDurable && biometricEnrollment != null && biometricBound) { try { biometricEnrollment?.commit(); biometricEnrollment = null; biometricBound = false } catch (_: Exception) { host.custodyMarkFault() } }
            if (kind == SetupWork.BIOMETRIC_BIND) { biometricBound = outcome.identityBound }
            relay.withErasedBytes(outcome.bytes) {
                apply(backend.workDone(ticket, kind, outcome.status, outcome.revision, it, SystemClock.elapsedRealtime()))
            } }
        if (outcome.replayBytes) outcome.bytes.fill(0)
        processSnapshot() }
    private data class WorkOutcome( val kind: Int, val revision: Int, val status: Int, val bytes: ByteArray, val commitDurable: Boolean = false, val identityBound: Boolean = false, val replayBytes: Boolean = false, )
    private fun executeSaveWork(kind: Int, revision: Int, workBytes: ByteArray): WorkOutcome {
        return try { when (kind) {
                SetupWork.SAVE_PREPARE, SetupWork.SAVE_STAGE, SetupWork.SAVE_COMMIT,
                SetupWork.SAVE_ACK, SetupWork.SAVE_RELEASE, SetupWork.RELEASE_GRANT -> {
                    val root = if (kind == SetupWork.SAVE_PREPARE || kind == SetupWork.SAVE_STAGE)
                        store().credentialRoot(null) else ByteArray(0)
                    try {
                        val os = when (kind) {
                            SetupWork.SAVE_PREPARE -> WalletNative.clock(activity.applicationContext)
                            SetupWork.SAVE_STAGE -> VaultSetupMonth.local().toByteArray(Charsets.US_ASCII)
                            else -> ByteArray(0)
                        }
                        val packet = try { requireNotNull(NativeBridge.setupSave(ticket, revision, kind, root, os)) }
                            finally { os.fill(0) }
                        try {
                            require(packet.size in 4..53)
                            val status = packet.packetReader().int
                            val bytes = packet.copyOfRange(4, packet.size)
                            WorkOutcome(kind, revision, status, bytes, commitDurable =
                                kind == SetupWork.SAVE_COMMIT && bytes.firstOrNull()?.toInt() == WalletSettlementResult.COMMITTED_CHANGED)
                        } finally { packet.fill(0) }
                    } finally { root.fill(0) }
                }
                SetupWork.BIOMETRIC_BIND -> { val enrollment = biometricEnrollment
                    if (enrollment == null) { WorkOutcome(kind, revision, SetupWorkResult.SKIPPED, ByteArray(0))
                    } else { val binding = WalletCredentialBinding.parse(workBytes)
                        if (binding == null) { WorkOutcome(kind, revision, SetupWorkResult.MISMATCH, ByteArray(0))
                        } else { binding.use { enrollment.bind(it)
                                WorkOutcome(kind, revision, SetupWorkResult.OK, ByteArray(0), identityBound = true) } } } }
                SetupWork.BIOMETRIC_RETIRE -> { val enrollment = biometricEnrollment
                    biometricEnrollment = null; biometricBound = false
                    if (enrollment != null) { enrollment.close() }
                    WorkOutcome(kind, revision, SetupWorkResult.OK, ByteArray(0))
                } else -> WorkOutcome(kind, revision, SetupWorkResult.FAILED, ByteArray(0)) }
        } catch (_: Exception) { WorkOutcome(kind, revision, SetupWorkResult.STORAGE, ByteArray(0)) } }
    private fun store(): AndroidMultiWalletStore { saveStore?.let { return it }
        val created = activity.createSetupStore(scope.owner)
        saveStore = created
        return created }
    private fun handleErase(snap: NativeSetupSnapshot): Boolean {
        val wiped = wipeWordBuffer()
        val delivered = clearDisplayAfterErase(snap)
        val clean = wiped && delivered && !host.custodyFault
        return settleSetupErase(clean, report = { verdict ->
            apply(backend.erased(ticket, snap.revision, eraseCause(snap), verdict, SystemClock.elapsedRealtime()))
        }, advanced = { reply ->
            val next = refresh()
            (next.action and SetupAction.SECRET_ERASE == 0 || next.revision != snap.revision) &&
                (reply == SetupOutcome.NONE || (isTerminalPhase(next.phase) && reply == next.outcome))
        }, fault = {
            eraseFailed = true
            retireInFlight = true
            host.custodyMarkFault()
            val request = pendingAdvanceRequest ?: displayRequest
            val advance = pendingAdvance
            pendingAdvance = null
            if (request != null) runCatching {
                advance?.invoke(WordDisplayReply.Failed(request, WordDisplayFailure.CLEANUP_UNCERTAIN))
            }
            prepareNativeRetire()
            val facts = host.setupFacts() or AdmissionFact.CLEANUP_FAULT
            if (!isTerminal) {
                runCatching { host.setupLifecycleEvent(LifecycleEvent.SETUP_FLOW_END, ticket, facts) }
            }
            runCatching { apply(backend.effectsDone(ticket, facts, SystemClock.elapsedRealtime())) }
            host.finishScope(scope, false) { finalizeRetire(false, snap) }
        })
    }
    private fun eraseCause(snap: NativeSetupSnapshot): Int { if (snap.quizEnd in 1..6) return snap.quizEnd
        return when (snap.outcome) { SetupOutcome.CANCELLED, SetupOutcome.BACKUP_EXHAUSTED -> SetupCause.CANCELLED
            SetupOutcome.EXPIRED -> SetupCause.EXPIRED
            SetupOutcome.INACTIVE, SetupOutcome.INTERRUPTED -> SetupCause.INTERRUPTED
            SetupOutcome.UNAVAILABLE -> SetupCause.UNAVAILABLE
            SetupOutcome.SCREEN_CAPTURE -> SetupCause.CAPTURE
            SetupOutcome.SCREENSHOT_EXPOSURE -> SetupCause.EXPOSURE else -> SetupCause.NONE } }
    private fun wipeWordBuffer(): Boolean { val bytes = wordBuffer
        if (bytes != null) bytes.fill(0)
        wordBuffer = null; wordBufferQuiz = false
        return bytes == null || bytes.all { it == 0.toByte() } }
    private fun clearDisplayAfterErase(snap: NativeSetupSnapshot): Boolean { val active = displayRequest != null || displayObserver != null || displayAwaitRequest != null
        if (!active && pendingAdvance == null) return true
        val reason = when { (snap.flags and SetupFlag.SUSPENDED) != 0 -> WordDisplayEnd.SUSPENDED
            pendingAdvanceKind == 1 || pendingAdvanceKind == 3 -> WordDisplayEnd.CONTINUED
            snap.phase == SetupPhase.WORDS_READY || snap.phase == SetupPhase.QUIZ_READY -> WordDisplayEnd.CONTINUED
            snap.outcome == SetupOutcome.EXPIRED -> WordDisplayEnd.EXPIRED
            snap.outcome == SetupOutcome.CANCELLED || snap.outcome == SetupOutcome.BACKUP_EXHAUSTED -> WordDisplayEnd.CANCELLED
            snap.outcome == SetupOutcome.SCREEN_CAPTURE -> WordDisplayEnd.CAPTURE
            snap.outcome == SetupOutcome.SCREENSHOT_EXPOSURE -> WordDisplayEnd.EXPOSURE else -> WordDisplayEnd.INTERRUPTED }
        val delivered = deliverDisplayTerminal(reason, uncertain = snap.cleanup == 2 && isTerminalPhase(snap.phase))
        displayConsumed = false
        return delivered }
    private fun handleRetire(snap: NativeSetupSnapshot) { val verified = prepareNativeRetire() && snap.cleanup != 2 && !host.custodyFault
        val facts = host.setupFacts() or (if (verified) 0 else AdmissionFact.CLEANUP_FAULT)
        val done = relay.acknowledge(snap.revision) {
            backend.effectsDone(ticket, facts, SystemClock.elapsedRealtime())
        } ?: return
        val receipt = refresh()
        val cleanupClean = verified && !host.custodyFault && isTerminalPhase(receipt.phase) &&
            setupRetirementConfirmed(done, receipt.flags, receipt.cleanup)
        if (!cleanupClean) host.custodyMarkFault()
        host.finishScope(scope, cleanupClean) { finalizeRetire(cleanupClean, snap) } }
    private fun prepareNativeRetire(): Boolean { var clean = wipeWordBuffer()
        if (!displayTerminalDelivered()) { deliverDisplayTerminal(WordDisplayEnd.CANCELLED, uncertain = false) }
        displayRequest = null; displayAwaitRequest = null; pendingConsume = null; pendingAdvance = null
        biometricEnrollment?.let { enrollment -> try { enrollment.close() } catch (_: Exception) { clean = false } }
        biometricEnrollment = null; biometricBound = false
        saveStore = null
        return clean }
    private fun finalizeRetire(clean: Boolean, prior: NativeSetupSnapshot) { if (retired) return
        retired = true; retireInFlight = false
        val snap = refresh()
        snapshot = snap
        observeSnapshot()
        val map = if (clean && !host.custodyFault) publicMap(snap) else failedSetupReceipt(id, generation, snap, prior)
        terminalMap = map
        terminalPublished = true
        val admission = credentialAdmission
        credentialAdmission = null; credentialChild = null
        admission?.success(map)
        if (host.setupScope === scope) host.setupScope = null
        if (host.setupFlow === this) host.setupFlow = null
        val terminal = terminalResult(map)
        // Report the successful setup before Flutter's next inventory read.
        // Rust still requires a safe window and preserves any outstanding cover.
        if (terminal.isSuccess) host.appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED)
        host.appPrivacyCover.reconsiderSafety()
        host.idlePreferences.endSecret(this)
        host.wordBorrowSettled()
        if (terminal.isSuccess) runCatching { activity.recordCompletedSetupLog(mode) }
        host.pendingSetupInterruption = RecoverySetupInterruption.confirmed(mode, terminal, !host.custodyFault && host.nativeScope == null)
        host.setupReceipt = map
        host.setupReceiptSavingRevision = snapshot?.savingRevision?.toLong()?.takeIf { it > 0 }
        host.setupReceiptCanAwaitCompletion = acceptedSave
        terminationWaiters.toList().forEach { runCatching { it(map) } }; terminationWaiters.clear()
        completionWaiters.toList().forEach { runCatching { it(map) } }; completionWaiters.clear()
        cancelWaiters.toList().forEach { runCatching { it(map) } }; cancelWaiters.clear()
        actionWaiters.toList().forEach { runCatching { it(map) } }; actionWaiters.clear() }
    private fun publishTerminalIfReady(snap: NativeSetupSnapshot) { if (terminalPublished) return
        if (snap.action and SetupAction.SECRET_ERASE != 0) return
        if (snap.action and SetupAction.RETIRE != 0) { if (!retireInFlight && !retired) { retireInFlight = true; handleRetire(snap) }
            return }
        if (snap.action == 0 && !retired) { if (!retireInFlight) { retireInFlight = true; handleRetire(snap) } } }
    fun receiveDisplay(method: String, request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) { if (request.id != id || request.generation != generation) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
        when (method) { "wordDisplay.setup.awaitTerminal" -> receiveAwaitTerminal(request, reply)
            "wordDisplay.setup.consume" -> receiveConsume(request, reply)
            "wordDisplay.setup.advance" -> receiveAdvance(request, reply)
            "quizDisplay.setup.choose" -> receiveChoose(request, reply) else -> reply(WordDisplayReply.Failed(request, WordDisplayFailure.INVALID_REQUEST)) } }
    private fun identityMatches(request: WordDisplayRequest): Boolean { if (request.id != id || request.generation != generation) return false
        if (request.revision != publicRevision) return false
        val snap = snapshot ?: refresh()
        val round = if (phaseWire(snap.phase) == "quizReady") snap.round else null
        return request.round == round && (request.round == null || round in 1..24) }
    private fun ensureDisplayFrame(request: WordDisplayRequest) { val identity = request.copy(slot = null)
        if (displayRequest != identity) { displayRequest = identity
            displayTerminal = null
            displayDelivered = false
            displayConsumed = false
            pendingConsume = null
            pendingAdvance = null
            pendingAdvanceKind = 0 } }
    private fun receiveAwaitTerminal(request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) { val identity = request.copy(slot = null)
        displayAwaitRequest = identity
        displayTerminal?.takeIf { it.request == identity }?.let { reply(it); return }
        if (!identityMatches(identity)) { reply(WordDisplayReply.Ended(identity, WordDisplayEnd.CANCELLED, uncertain = isTerminal && snapshot?.cleanup == 2))
            return }
        if (displayObserver != null) { reply(WordDisplayReply.Failed(identity, WordDisplayFailure.BUSY)); return }
        displayObserver = reply }
    private fun receiveConsume(request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) { val snap = refresh()
        displayAwaitRequest = displayAwaitRequest ?: request.copy(slot = null)
        if (!identityMatches(request) || snap.phase != SetupPhase.WORDS_READY) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
        if (displayConsumed || displayDelivered || displayTerminal != null) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
        if (displayObserver == null) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
        ensureDisplayFrame(request)
        pendingConsume = reply
        processSnapshot()
        resolvePendingDisplay() }
    private fun receiveAdvance(request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) { val snap = refresh()
        if (request.round == null) { if (!identityMatches(request) || snap.phase != SetupPhase.WORDS_READY || !displayDelivered || displayObserver == null || pendingAdvance != null) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
            ensureDisplayFrame(request)
            pendingAdvance = reply; pendingAdvanceKind = 1
            pendingAdvanceRequest = request.copy(slot = null)
            releasedWordsRevision = request.revision
            val result = apply(backend.action(ticket, SetupCommand.ADVANCE_WORDS, snap.revision, 0, SystemClock.elapsedRealtime(), host.setupFacts()))
            if (result.setupReply() != SetupOutcome.NONE) { pendingAdvance = null; pendingAdvanceKind = 0
                releasedWordsRevision = null
                reply(WordDisplayReply.Failed(request, result.setupDisplayFailure(WordDisplayFailure.INVALID_REQUEST))); return }
            processSnapshot()
            return }
        val answerPending = quizAnswered
        if (!answerPending) { if (request.revision != publicRevision || snap.phase != SetupPhase.QUIZ_READY || request.round != snap.round.toInt() || pendingAdvance != null) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
            pendingAdvance = reply; pendingAdvanceKind = 2
            pendingAdvanceRequest = request.copy(slot = null)
            processSnapshot()
            resolvePendingDisplay()
            return }
        if (request.revision != publicRevision || snap.phase != SetupPhase.QUIZ_READY || request.round != snap.round.toInt() || pendingAdvance != null) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
        pendingAdvance = reply; pendingAdvanceKind = 3
        pendingAdvanceRequest = request.copy(slot = null)
        quizAnswered = false
        val result = apply(backend.action(ticket, SetupCommand.ADVANCE_QUIZ, snap.revision, 0, SystemClock.elapsedRealtime(), host.setupFacts()))
        if (result.setupReply() != SetupOutcome.NONE) { pendingAdvance = null; pendingAdvanceKind = 0
            reply(WordDisplayReply.Failed(request, result.setupDisplayFailure(WordDisplayFailure.INVALID_REQUEST))); return }
        processSnapshot() }
    private fun receiveChoose(request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) { val snap = refresh()
        if (!identityMatches(request) || snap.phase != SetupPhase.QUIZ_READY || !quizDisplayVisible() || quizAnswered || request.round == null || request.slot == null || request.round != snap.round.toInt()) { reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ)); return }
        ensureDisplayFrame(request)
        quizAnswered = true
        val chosen = apply(backend.action(ticket, SetupCommand.CHOOSE_QUIZ, snap.revision, (request.slot - 1).toLong(), SystemClock.elapsedRealtime(), host.setupFacts()))
        if (chosen.setupReply() != SetupOutcome.CHOICE_CORRECT && chosen.setupReply() != SetupOutcome.CHOICE_WRONG) { quizAnswered = false
            reply(WordDisplayReply.Failed(request, chosen.setupDisplayFailure(WordDisplayFailure.STALE_READ))); return }
        val next = refresh()
        val correct = chosen.setupReply() == SetupOutcome.CHOICE_CORRECT
        reply(WordDisplayReply.Answered(request.copy(slot = null), correct, next.triesLeft)) }
    private fun quizDisplayVisible(): Boolean = displayDelivered && displayTerminal == null
    private fun resolvePendingDisplay() { val snap = snapshot ?: refresh()
        if (wordBuffer != null && !workInFlight) when { pendingConsume != null && snap.phase == SetupPhase.WORDS_READY && !wordBufferQuiz && wordBuffer?.size == 48 -> { val callback = pendingConsume; pendingConsume = null
                val request = checkNotNull(displayRequest)
                displayDelivered = true; displayConsumed = true
                callback?.invoke(wordsReply(request, 24, null)) }
            (pendingAdvanceKind == 2 || pendingAdvanceKind == 3) && snap.phase == SetupPhase.QUIZ_READY && wordBufferQuiz && wordBuffer?.size == 22 -> { val callback = pendingAdvance; val kind = pendingAdvanceKind
                val identity = WordDisplayRequest(id, generation, publicRevision, snap.round.coerceIn(1, 24))
                ensureDisplayFrame(identity)
                displayDelivered = true; displayConsumed = true
                pendingAdvance = null; pendingAdvanceKind = 0; pendingAdvanceRequest = null
                callback?.invoke(wordsReply(identity, 5, snap.triesLeft.coerceIn(1, 3))) } }
        if (pendingAdvanceKind == 1 && pendingAdvance != null && snap.phase == SetupPhase.WORDS_READY && (snap.flags and SetupFlag.WORDS_RELEASED) != 0 && snap.action == 0) { val callback = pendingAdvance; val identity = pendingAdvanceRequest ?: checkNotNull(displayRequest)
            pendingAdvance = null; pendingAdvanceKind = 0
            callback?.invoke(WordDisplayReply.Retired(identity, uncertain = false)) }
        if (pendingAdvanceKind == 3 && pendingAdvance != null && !workInFlight && (snap.phase == SetupPhase.CONFIRMED || snap.phase == SetupPhase.EXHAUSTED) && snap.action == 0) { val callback = pendingAdvance; val identity = pendingAdvanceRequest ?: checkNotNull(displayRequest)
            pendingAdvance = null; pendingAdvanceKind = 0
            val request = identity.finishedQuiz(publicRevision)
            callback?.invoke(WordDisplayReply.Advanced(request, if (snap.phase == SetupPhase.CONFIRMED) SetupBackupPhase.CONFIRMED else SetupBackupPhase.EXHAUSTED)) }
        if (pendingAdvanceKind == 3 && pendingAdvance != null && !workInFlight && isTerminalPhase(snap.phase)) { val callback = pendingAdvance; val identity = pendingAdvanceRequest ?: checkNotNull(displayRequest)
            pendingAdvance = null; pendingAdvanceKind = 0
            callback?.invoke(WordDisplayReply.Failed(identity, WordDisplayFailure.CLEANUP_UNCERTAIN)) } }
    private fun wordsReply(request: WordDisplayRequest, count: Int, triesLeft: Int?): WordDisplayReply.Words { val bytes = checkNotNull(wordBuffer)
        val quiz = count == 5
        return WordDisplayReply.Words(request, dictionary, { position -> if (position !in 0 until count) null else { val offset = if (quiz) 12 + position * 2 else position * 2
                    if (offset + 1 >= bytes.size) null else ((bytes[offset].toInt() and 255) shl 8) or (bytes[offset + 1].toInt() and 255) }
            }, { wipeWordBuffer() }, triesLeft) }
    private fun displayTerminalDelivered(): Boolean = displayTerminal != null
    private fun deliverDisplayTerminal(reason: WordDisplayEnd, uncertain: Boolean): Boolean {
        val request = displayRequest ?: displayAwaitRequest ?: pendingAdvanceRequest ?: return false
        val terminal = WordDisplayReply.Ended(request, reason, uncertain)
        displayTerminal = terminal
        displayDelivered = false; displayConsumed = false
        val observer = displayObserver
        displayObserver = null
        val notified = runCatching { observer?.invoke(terminal) }.isSuccess
        val consume = pendingConsume
        pendingConsume = null
        val settled = runCatching {
            consume?.invoke(WordDisplayReply.Failed(request, if (uncertain) WordDisplayFailure.CLEANUP_UNCERTAIN else WordDisplayFailure.INACTIVE))
        }.isSuccess
        return notified && settled
    }
    private fun resetDisplayForNewFrame() { displayRequest = null; displayAwaitRequest = null; displayObserver = null; displayTerminal = null
        displayDelivered = false; displayConsumed = false; pendingConsume = null; pendingAdvance = null
        pendingAdvanceKind = 0; pendingAdvanceRequest = null; quizAnswered = false
        wipeWordBuffer() }
    fun recoveryInputBegin(engine: Any?, request: RecoveryInputRequest): Map<String, Any?> { fun failed(code: VaultFailureCode) = request.reply("failed", mapOf("code" to if (code in setOf(VaultFailureCode.BUSY, VaultFailureCode.INACTIVE, VaultFailureCode.CANCELLED, VaultFailureCode.EXPIRED, VaultFailureCode.DENIED, VaultFailureCode.UNAVAILABLE)) androidVaultChannelCode(code) else "vault_storage"))
        try { val snap = refresh()
            if (!matches(SetupFlowRequest(request.id, request.generation)) || snap.phase != SetupPhase.RESTORE_INPUT || request.revision != publicRevision || !scope.owner.isCurrent || host.credentialFlutterEngine !== engine || activity.recoveryCustodyFault() || !host.isForeground || host.nativeWindowFocused.not() || host.appPrivacyCover.held || displaySuspended)
                return failed(VaultFailureCode.CANCELLED)
            if (restoreInputOperation != null) return failed(VaultFailureCode.BUSY)
            val token = backend.token(ticket)
            if (token.first != VaultStatusCode.OK || token.second.size != 32) { token.second.fill(0)
                return failed(VaultFailureCode.CANCELLED) }
            restoreInputOperation = request.operation
            return request.reply("input", mapOf("token" to token.second))
        } catch (error: Exception) { return failed(AndroidVaultStore.failureCode(error)) } }
    fun recoveryInputSubmit(request: RecoveryInputRequest): Map<String, Any?> { fun failed(code: VaultFailureCode) = request.reply("failed", mapOf("code" to if (code in setOf(VaultFailureCode.BUSY, VaultFailureCode.INACTIVE, VaultFailureCode.CANCELLED, VaultFailureCode.EXPIRED, VaultFailureCode.DENIED, VaultFailureCode.UNAVAILABLE)) androidVaultChannelCode(code) else "vault_storage"))
        val token = request.token ?: return failed(VaultFailureCode.INVALID_INPUT)
        val indices = request.indices ?: return failed(VaultFailureCode.INVALID_INPUT)
        if (restoreInputOperation != request.operation || request.revision != publicRevision)
            return failed(VaultFailureCode.CANCELLED)
        val buffer = ByteBuffer.allocateDirect(48)
        return try { buffer.put(indices); buffer.flip()
            val result = apply(backend.submit(ticket, token, buffer, SystemClock.elapsedRealtime()))
            when (result.setupReply()) { SetupOutcome.NONE -> { restoreInputOperation = null
                    processSnapshot()
                    request.reply("accepted") }
                SetupOutcome.INVALID_WORDS -> { restoreInputOperation = null
                    processSnapshot()
                    request.reply("invalidWords") }
                SetupOutcome.INACTIVE -> { request.reply("failed", mapOf("code" to "vault_inactive")) }
                SetupOutcome.STALE, SetupOutcome.ABSENT, SetupOutcome.CANCELLED -> request.reply("failed", mapOf("code" to "vault_cancelled"))
                SetupOutcome.INVALID_REQUEST -> request.reply("failed", mapOf("code" to "vault_cancelled")) else -> failed(VaultFailureCode.STORAGE) }
        } catch (error: Exception) { failed(AndroidVaultStore.failureCode(error))
        } finally { buffer.clear(); repeat(buffer.capacity()) { buffer.put(0) }; buffer.clear() } }
    fun recoveryInputCancel(request: RecoveryInputRequest): Map<String, Any?> { val snap = refresh()
        if (!matches(SetupFlowRequest(request.id, request.generation)) || snap.phase != SetupPhase.RESTORE_INPUT || request.revision != publicRevision || restoreInputOperation != request.operation) { return request.reply("absent") }
        restoreInputOperation = null
        val result = apply(backend.action(ticket, SetupCommand.INPUT_CANCEL, snap.revision, 0, SystemClock.elapsedRealtime(), host.setupFacts()))
        if (result.status != VaultStatusCode.OK || relay.storageFault)
            return request.reply("failed", mapOf("code" to "vault_storage"))
        return request.reply(if (result.setupReply() == SetupOutcome.CLOSED) "closed" else "absent") }
    fun awaitTermination(completion: (Map<String, Any>) -> Unit) { refresh()
        if (retired || terminalPublished) { val map = terminalMap ?: publicMap(snapshot ?: refresh())
            if (isTerminal) { completion(map); return } }
        if (isTerminal && snapshot?.action == 0 && !retireInFlight) processSnapshot()
        if (retired || terminalPublished) { completion(terminalMap ?: publicMap(snapshot ?: refresh())); return }
        terminationWaiters += completion
        processSnapshot() }
    fun awaitCompletion(completion: (Map<String, Any>) -> Unit) { refresh()
        val map = terminalMap
        if (retired || terminalPublished) { completion(map ?: publicMap(snapshot ?: refresh())); return }
        if (isTerminal) processSnapshot()
        completionWaiters += completion
        processSnapshot() }
    fun cancelFlow(completion: (Map<String, Any>) -> Unit) { refresh()
        if (retired || terminalPublished) { completion(terminalMap ?: publicMap(snapshot ?: refresh())); return }
        if (isTerminal) { cancelWaiters += completion; processSnapshot(); return }
        cancelWaiters += completion
        val snap = snapshot ?: refresh()
        apply(backend.action(ticket, SetupCommand.CANCEL, snap.revision, 0, SystemClock.elapsedRealtime(), host.setupFacts()))
        processSnapshot() }
    private fun canSuspendDisplay(snap: NativeSetupSnapshot): Boolean =
        !isTerminalPhase(snap.phase) &&
            (snap.phase == SetupPhase.WORDS_READY ||
                snap.phase == SetupPhase.QUIZ_READY ||
                (snap.flags and SetupFlag.BORROW_OPEN) != 0)
    fun onCoverSuspended() { if (retired || !isActive()) return
        val snap = refresh()
        if (!canSuspendDisplay(snap)) return
        if (suspendedRevision == null) { suspendedRevision = publicRevision
            suspendedRustRevision = snap.revision }
        val event = host.setupLifecycleEvent(LifecycleEvent.SETUP_SUSPEND, ticket, host.setupFacts())
        if ((event.dirtyOwners and DirtyOwner.SETUP) == 0) processSnapshot() }
    fun onCoverResumed() { if (retired || !isActive()) return
        val current = refresh()
        if ((current.flags and SetupFlag.SUSPENDED) == 0 && suspendedRevision == null) return
        val event = host.setupLifecycleEvent(LifecycleEvent.SETUP_RESUME, ticket, host.setupFacts())
        if ((event.dirtyOwners and DirtyOwner.SETUP) == 0) processSnapshot()
        val snap = refresh()
        if ((snap.flags and SetupFlag.SUSPENDED) == 0) { suspendedRevision = null
            suspendedRustRevision = null } }
    fun flowEnd() { if (retired) return
        host.setupLifecycleEvent(LifecycleEvent.SETUP_FLOW_END, ticket, host.setupFacts())
        processSnapshot() }
    fun close() { if (!retired) cancelFlow {} }
    fun interrupt() { if (!retired) flowEnd() }
    fun onLifecycleInterrupt() { flowEnd() }
    fun onOwnerFault() { host.custodyMarkFault()
        processSnapshot() }
    fun onLifecycleEnd() { flowEnd() }
    private fun isActive(): Boolean = snapshot?.let { !isTerminalPhase(it.phase) } ?: true
}

internal fun settleSetupErase(
    clean: Boolean, report: (Int) -> LifecycleResult, advanced: (Int) -> Boolean, fault: () -> Unit,
): Boolean {
    val accepted = try {
        val result = report(if (clean) 1 else 0)
        clean && result.status == VaultStatusCode.OK && result.reply != SetupOutcome.STORAGE &&
            result.reply != SetupOutcome.CLEANUP_UNCERTAIN && advanced(result.reply)
    } catch (_: Exception) { false }
    if (!accepted) fault()
    return accepted
}

internal fun setupRetirementConfirmed(done: LifecycleResult, flags: Int, cleanup: Int): Boolean =
    done.status == VaultStatusCode.OK && flags and SetupFlag.RETIRED != 0 && cleanup == 1 &&
        done.reply !in setOf(SetupOutcome.INVALID_REQUEST, SetupOutcome.ABSENT, SetupOutcome.STALE,
            SetupOutcome.STORAGE, SetupOutcome.CLEANUP_UNCERTAIN)

private fun quizEndWire(cause: Int): String? = when (cause) { SetupCause.CANCELLED -> "cancelled"
    SetupCause.INTERRUPTED -> "interrupted"
    SetupCause.UNAVAILABLE -> "unavailable"
    SetupCause.EXPIRED -> "expired"
    SetupCause.CAPTURE -> "capture"
    SetupCause.EXPOSURE -> "exposure" else -> null }

// Fail only the outgoing receipt. Rust owns the snapshot and its revision.
internal fun failedSetupReceipt(
    id: String, generation: Long, current: NativeSetupSnapshot, prior: NativeSetupSnapshot,
): Map<String, Any> = buildMap {
    put("version", 1)
    put("id", id)
    put("generation", generation)
    put("revision", current.publicRevision.toLong())
    put("phase", "failed")
    val cause = current.quizEnd.takeUnless { it == SetupCause.NONE } ?: prior.quizEnd
    quizEndWire(cause)?.let {
        put("quizEnd", it)
        put("cleanup", "uncertain")
    }
    val outcomes = listOf(current.outcome, prior.outcome)
    put("code", when {
        cause == SetupCause.EXPOSURE -> "vault_recovery_screenshot_exposure"
        cause == SetupCause.CAPTURE -> "vault_screen_capture_active"
        SetupOutcome.SCREENSHOT_EXPOSURE in outcomes -> "vault_recovery_screenshot_exposure"
        SetupOutcome.SCREEN_CAPTURE in outcomes -> "vault_screen_capture_active"
        else -> "vault_storage"
    })
}

internal fun readSetupSnapshot(ticket: Long, read: () -> NativeSetupSnapshot): NativeSetupSnapshot? =
    try { read().takeIf { it.ticket == ticket } } catch (_: Exception) { null }
