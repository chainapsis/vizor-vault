package com.keplr.vizor.vault

import android.os.SystemClock
import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/** Setup, recovery and word-channel operations share the Activity's exact lifecycle owners. */
internal class AndroidSetupSession(private val activity: MainActivity, private val host: Host) {
    interface Host {
        val nativeScope: NativeScope?
        val isForeground: Boolean
        val custodyBusy: Boolean
        val custodyFault: Boolean
        val credentialFlutterEngine: FlutterEngine?
        val nativeWindowFocused: Boolean
        val probeExecutor: Executor
        val idlePreferences: AndroidIdlePreferenceController
        val privateWorkEffects: PrivateWorkEffects
        val appPrivacyCover: AppPrivacyCover
        var pendingSetupInterruption: RecoverySetupInterruption?
        var recoveryOwner: AndroidRecoveryOwner?
        var wordDisplay: WordDisplayOwner?
        var phraseAuthorizationReady: (() -> Unit)?
        var extraWordInput: ExtraWordInputOwner?
        var phraseStarting: Boolean
        var phraseFault: Boolean
        var recoveryStarting: Boolean
        var recoveryFault: Boolean
        var setupFlow: SetupFlowOwner?
        var setupScope: NativeScope?
        var setupReceipt: Map<String, Any>?
        var setupReceiptSavingRevision: Long?
        var setupReceiptCanAwaitCompletion: Boolean
        var setupBeginPending: Boolean
        fun screenIsInteractive(): Boolean
        fun reserveScope(kind: ScopeKind, id: String): NativeScope
        fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit = {}): Unit
        fun bindScopeWork(scope: NativeScope, workKind: Int): PrivateWorkRegistration?
        fun showWalletLockFailureGuidance(): Unit
        fun publishSessionRetirement(publicFramePainted: Boolean): Unit
    }

    internal val words = AndroidWordChannels(activity, host)

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "launchPhraseView" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid phrase viewing request.", null)
                else words.presentPhrase(id, result as? CredentialOperationAdmission) { outcome -> deliverPhraseViewResult(id, outcome, result) }
            }
            "cancelPhraseView" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                val owner = host.wordDisplay?.takeIf { !it.request.setup && it.request.id == id && !it.isTerminal }
                if (id == null) result.error("invalid_argument", null, null)
                else if (owner == null) result.success(mapOf("version" to 1, "id" to id, "status" to "absent"))
                else owner.close(if (owner.delivered) WordDisplayEnd.CLOSED else WordDisplayEnd.CANCELLED) { clean ->
                    if (!clean) result.error("vault_storage", null, null)
                    else result.success(mapOf("version" to 1, "id" to id, "status" to "closed"))
                }
            }
            "closePassphraseWallet" -> {
                val arguments = call.arguments as? Map<*, *>
                val id = arguments?.get("id") as? String
                val valid = arguments != null && arguments.size == 2 && arguments["version"] == 1 &&
                    id != null && id.matches(Regex("^[0-9a-f]{64}$"))
                if (!valid) {
                    result.error("invalid_argument", "Invalid vault close request.", null)
                } else if (!host.isForeground) {
                    result.error("vault_inactive", "Vault closure is unavailable now.", null)
                } else {
                    fun closeSelected() {
                        val scope = try { host.reserveScope(ScopeKind.PASSPHRASE, checkNotNull(id)) }
                        catch (error: Exception) {
                            result.error(
                                androidVaultChannelCode(AndroidVaultStore.failureCode(error)),
                                "Vault closure is unavailable now.",
                                null,
                            )
                            return
                        }
                        scope.committed = true
                        activity.nativeVault.closePassphraseContext(SystemClock.elapsedRealtime() + 120_000) { outcome ->
                            val failure = outcome.exceptionOrNull() as? VaultFailure
                            host.finishScope(scope, outcome.isSuccess && !activity.nativeVault.hasCleanupFault) {
                                if (outcome.isFailure) result.error(
                                    androidVaultChannelCode(failure?.code ?: VaultFailureCode.NATIVE),
                                    "Vault closure was not confirmed.",
                                    null,
                                ) else result.success(mapOf(
                                    "version" to 1,
                                    "id" to id,
                                    "status" to if (outcome.getOrThrow()) "closed" else "absent",
                                ))
                            }
                        }
                    }
                    val overlay = host.extraWordInput?.takeIf { it.hasWork }
                    if (overlay != null && overlay.id == id) overlay.close { cleanup ->
                        if (cleanup.isFailure) result.error(
                            "vault_storage", "Vault closure was not confirmed.", null,
                        ) else closeSelected()
                    } else closeSelected()
                }
            }
            "beginSetupFlow", "continueSetupFlow", "readSetupFlow", "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination" -> {
                handleSetupFlow(call.method, call.arguments, result)
            }
            else -> return false
        }
        return true
    }

    fun interruptWords() {
        host.extraWordInput?.close()
        if (host.recoveryOwner?.restoreInputActive == true) interruptSetupFlow()
        host.wordDisplay?.takeIf { !it.isTerminal }?.let {
            host.appPrivacyCover.protectForOsTransition()
            it.interrupt()
        }
    }

    fun receiveInput(flutterEngine: FlutterEngine, method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) =
        words.receiveInput(flutterEngine, method, arguments, reply)

    fun receiveDisplay(flutterEngine: Any, method: String, request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) =
        words.receiveDisplay(flutterEngine, method, request, reply)

    fun handleBeginWalletAddition(arguments: Any?, result: MethodChannel.Result) {
        val painted = PresentationRequest.lockWallet(arguments)
        if (painted == null) {
            result.error("invalid_argument", "Invalid wallet lock request.", null)
            return
        }
        if (activity.recoveryCustodyFault()) {
            result.error("vault_storage", "Custody cleanup was not confirmed.", null)
            return
        }
        if (!host.isForeground) {
            result.error("vault_inactive", "Wallet lock is unavailable now.", null)
            return
        }
        if (activity.recoveryCustodyBusy() || host.nativeScope != null || activity.cameraAdmissions.hasOwner) {
            result.error("vault_busy", "Wallet lock is unavailable now.", null)
            return
        }
        val owner = try {
            AndroidVaultStorageGate.process.reserveOwner()
        } catch (error: Exception) {
            result.error(
                androidVaultChannelCode(AndroidVaultStore.failureCode(error)),
                "Wallet lock is unavailable now.",
                null,
            )
            return
        }
        val admissionTicket = activity.rustAdmission.ticket()
        fun current(): Boolean = owner.isCurrent && host.isForeground &&
            activity.rustAdmission.isCurrent(admissionTicket)
        host.probeExecutor.execute {
            val capacity = runCatching { activity.inspectOwnedNativeCapacityReached(owner) }
            activity.runOnUiThread {
                if (!current()) {
                    owner.close()
                    result.error("vault_inactive", "Recovery was interrupted.", null)
                    return@runOnUiThread
                }
                capacity.fold(
                    onSuccess = { full ->
                        if (full) {
                            owner.close()
                            result.success(mapOf("version" to 1, "status" to "full"))
                            return@fold
                        }
                        // Cleared public entry paint may already cover this transfer; OS/fault plates still win.
                        host.publishSessionRetirement(publicFramePainted = painted)
                        host.probeExecutor.execute {
                            var transfer = runCatching { activity.beginNativeWalletAddition(::current) }
                            var lockConfirmed = transfer.isSuccess
                            if (transfer.isFailure && owner.isCurrent) {
                                lockConfirmed = runCatching {
                                    activity.revokeNativeWalletAddition { owner.isCurrent }
                                }.isSuccess
                            } else if (transfer.isSuccess && !current()) {
                                lockConfirmed = runCatching {
                                    activity.revokeNativeWalletAddition { owner.isCurrent }
                                }.isSuccess
                                transfer = Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
                            }
                            activity.runOnUiThread {
                                val deliveredCurrent = current()
                                if (lockConfirmed) {
                                    if (painted && transfer.isSuccess && deliveredCurrent && !host.appPrivacyCover.held) host.appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED)
                                    else host.appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                                } else {
                                    if (owner.isCurrent) owner.block()
                                    host.showWalletLockFailureGuidance()
                                }
                                // Release the storage owner before publishing a
                                // terminal result that may immediately admit setup.
                                owner.close()
                                transfer.fold(
                                    onSuccess = {
                                        if (deliveredCurrent) {
                                            result.success(mapOf("version" to 1, "status" to "locked"))
                                        } else {
                                            result.error("vault_inactive", "Recovery was interrupted.", null)
                                        }
                                    },
                                    onFailure = { error ->
                                        val failure = (error as? VaultFailure)
                                            ?: VaultFailure(VaultFailureCode.STORAGE)
                                        val code = if (deliveredCurrent) {
                                            androidVaultChannelCode(failure.code)
                                        } else {
                                            "vault_inactive"
                                        }
                                        result.error(
                                            code,
                                            if (lockConfirmed) {
                                                "Wallet lock did not complete."
                                            } else {
                                                "Custody cleanup was not confirmed."
                                            },
                                            failure.diagnostic?.wire(),
                                        )
                                    },
                                )
                            }
                        }
                    },
                    onFailure = {
                        owner.close()
                        result.error("vault_storage", "Vault capacity is unavailable.", null)
                    },
                )
            }
        }
    }

    private enum class RecoveryEntryAuthorization { EMPTY_STORE, CLAIMED_ADDITION }

    fun interruptSetupFlow() {
        host.setupFlow?.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
    }

    /** Admission and its exact storage owner survive the public Flutter Lock page. */
    fun admitSetupFlow(request: SetupFlowRequest, result: MethodChannel.Result) {
        val engine = host.credentialFlutterEngine
        when {
            !host.isForeground -> { setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE)); return }
            activity.recoveryCustodyFault() -> { setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE)); return }
            host.setupFlow != null || activity.recoveryCustodyBusy() -> { setupCallFailure(result, VaultFailure(VaultFailureCode.BUSY)); return }
        }
        val launch = checkNotNull(request.launch)
        val mode = launch.mode
        val profile = launch.profile
        val scope = try { host.reserveScope(ScopeKind.RECOVERY, java.util.UUID.randomUUID().toString()) }
            catch (error: Exception) { setupCallFailure(result, error); return }
        host.recoveryStarting = true
        var session: AndroidRecoverySession? = null
        var presented: AndroidRecoveryOwner? = null
        var owner: SetupFlowOwner? = null
        var reported = false
        var presentationFailure: Result<Unit>? = null
        var entryAuthorization: RecoveryEntryAuthorization? = null
        var additionAttempt: ByteArray? = null
        fun finish(outcome: Result<Unit>) {
            val verified = verifiedCustodyCleanup(outcome, activity.recoveryCustodyFault())
            val actual = if (verified) outcome else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            host.finishScope(scope, verified) {
                val current = owner
                if (current != null) {
                    current.recordQuizFailure((outcome.exceptionOrNull() as? VaultFailure)?.code)
                    if (current.quizProtected) host.wordDisplay?.takeIf { it.request.setup && it.request.id == current.id &&
                        it.request.generation == current.generation }?.close(words.wordDisplayEnd(actual.exceptionOrNull()))
                    // Receipt is published before callbacks can begin a successor.
                    if (host.setupFlow === current) { host.setupFlow = null; host.setupScope = null }
                    host.appPrivacyCover.reconsiderSafety()
                    if (actual.isSuccess) runCatching { recordSetupCompletion(mode) }
                    current.finish(actual) {
                        host.setupReceipt = it
                        host.setupReceiptSavingRevision = current.savingRevision
                        host.setupReceiptCanAwaitCompletion = presented?.acceptedCreateSave == true
                    }
                    host.idlePreferences.endSecret(current)
                    host.wordDisplay?.takeIf { it.request.setup && it.request.id == current.id &&
                        it.request.generation == current.generation }?.close(words.wordDisplayEnd(actual.exceptionOrNull()))
                    host.appPrivacyCover.wordBorrowSettled()
                } else setupCallFailure(result, actual.exceptionOrNull() ?: VaultFailure(VaultFailureCode.NATIVE))
                host.pendingSetupInterruption = RecoverySetupInterruption.confirmed(mode, actual, verified && host.nativeScope == null)
            }
        }
        fun report(result: Result<Unit>) {
            if (reported) return
            reported = true
            val outcome = presentationFailure ?: result
            if (entryAuthorization != RecoveryEntryAuthorization.CLAIMED_ADDITION || outcome.isSuccess) {
                finish(outcome)
                return
            }
            val mayRetry = owner?.cancellationAllowsAdditionRetry == true
            host.probeExecutor.execute {
                val revoked = runCatching {
                    if ((outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED &&
                        host.isForeground && scope.owner.isCurrent && mayRetry) {
                        activity.renewNativeWalletAddition(checkNotNull(additionAttempt), scope.owner)
                    } else activity.revokeNativeWalletAddition { scope.owner.isCurrent }
                }.onFailure { runCatching { activity.revokeNativeWalletAddition { scope.owner.isCurrent } } }
                activity.runOnUiThread {
                    finish(if (revoked.isSuccess) outcome else Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
                }
            }
        }
        try {
            scope.committed = true
            val inventory = activity.inspectOwnedNativeInventory(scope.owner)
            activity.rustAdmission.transition {
                activity.cameraAdmissions.invalidate()?.invoke()
                when (inventory.state) {
                    VaultInventoryState.EMPTY -> {
                        if (!activity.resetNativeOwner()) throw VaultFailure(VaultFailureCode.STORAGE)
                        if (!WalletNative.lock()) throw VaultFailure(VaultFailureCode.BUSY)
                        entryAuthorization = RecoveryEntryAuthorization.EMPTY_STORE
                    }
                    VaultInventoryState.LOCKED -> {
                        additionAttempt = activity.claimNativeWalletAdditionRecovery()
                        entryAuthorization = RecoveryEntryAuthorization.CLAIMED_ADDITION
                        if (!activity.resetNativeOwner()) throw VaultFailure(VaultFailureCode.STORAGE)
                    }
                    else -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                }
            }
            val ownerTicket = activity.rustAdmission.ticket()
            val recoveryNative = activity.createRecoveryNative {
                activity.rustAdmission.dispatch(ownerTicket) { activity.resetNativeOwner() } ?: false
            }
            val setupWork = host.bindScopeWork(scope, RustPrivateWork.SETUP)
                ?: throw VaultFailure(VaultFailureCode.BUSY)
            if (!setupWork.phase(PrivateWorkPhase.RETAINED)) throw VaultFailure(VaultFailureCode.INACTIVE)
            val accepted = SetupFlowOwner(setupWork, request.id, activity.setupBiometricName(), activity.setupBiometricAvailability(),
                startNative = start@{ method, biometrics ->
                    try {
                        if (host.credentialFlutterEngine !== engine) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!scope.owner.isCurrent || activity.recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
                        presented?.let {
                            it.restartCredential(checkNotNull(scope.credential), method, biometrics)
                            return@start
                        }
                        lateinit var overlay: AndroidRecoveryOwner
                        overlay = AndroidRecoveryOwner(host.privateWorkEffects, activity, {
                            AndroidRecoverySession(recoveryNative, android.os.SystemClock::elapsedRealtime, mode)
                                .also { session = it }
                        }, profile, activity.nativeVault, mode = mode,
                            setupMethod = method, setupUseBiometrics = biometrics,
                            safe = { host.credentialFlutterEngine === engine && scope.owner.isCurrent &&
                                host.isForeground && host.screenIsInteractive() && !activity.isDestroyed && !activity.isFinishing },
                            credentialAccepted = { checkNotNull(owner).credentialAccepted() },
                            credentialRewound = { checkNotNull(owner).rewindCredential() },
                            credentialCancelled = { checkNotNull(owner).returnToSetupChoice() },
                            publicPhase = { phase ->
                                val current = checkNotNull(owner)
                                if (host.setupFlow === current && !current.isTerminal) {
                                    if (!overlay.detachForPublic()) throw VaultFailure(VaultFailureCode.STORAGE)
                                    host.appPrivacyCover.reconsiderSafety()
                                    current.publishPublic(phase,
                                        if (phase == SetupBackupPhase.QUIZ_READY) overlay.quizRound else null,
                                        if (phase == SetupBackupPhase.QUIZ_READY) overlay.quizTriesLeft else null) { snapshot ->
                                        if (phase == SetupBackupPhase.WORDS_READY)
                                            words.installSetupWordDisplay(snapshot, scope, overlay, current)
                                    }
                                    if (!current.quizProtected) host.idlePreferences.endSecret(current)
                                    if (phase == SetupBackupPhase.RESTORE_INPUT) host.idlePreferences.beginSecret(current)
                                }
                            }) { outcome ->
                            if (host.recoveryOwner === overlay) host.recoveryOwner = null
                            if ((outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE) host.recoveryFault = true
                            report(outcome)
                        }
                        presented = overlay
                        host.recoveryOwner = overlay
                        overlay.start(checkNotNull(scope.credential))
                    } catch (error: Exception) {
                        val cleanup = runCatching { session?.close() }
                        val code = if (cleanup.isFailure) VaultFailureCode.STORAGE else AndroidVaultStore.failureCode(error)
                        if (code == VaultFailureCode.STORAGE) host.recoveryFault = true
                        presentationFailure = Result.failure(VaultFailure(code))
                        presented?.close() ?: report(checkNotNull(presentationFailure))
                    }
                },
                mode = mode,
                backupAction = { action ->
                    try {
                        if (host.credentialFlutterEngine !== engine) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!host.isForeground) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!scope.owner.isCurrent || activity.recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
                        val overlay = checkNotNull(presented)
                        if (host.wordDisplay?.borrowed == true || !words.wordDisplaySafe(checkNotNull(engine)))
                            throw VaultFailure(VaultFailureCode.CANCELLED)
                        overlay.continuePublicBackup(action)
                    } catch (error: Exception) {
                        presentationFailure = Result.failure(VaultFailure(AndroidVaultStore.failureCode(error)))
                        presented?.close() ?: report(checkNotNull(presentationFailure))
                    }
                },
                cancelNative = { reason ->
                    if (presented != null) {
                        presented?.cancelSetup(reason)
                    } else report(Result.failure(VaultFailure(reason)))
                },
                resumeCredential = {
                    try {
                        if (host.credentialFlutterEngine !== engine) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!scope.owner.isCurrent || activity.recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
                        checkNotNull(presented).resumeCredential(checkNotNull(scope.credential))
                    } catch (failure: Exception) {
                        presentationFailure = Result.failure(VaultFailure(AndroidVaultStore.failureCode(failure)))
                        presented?.close() ?: report(checkNotNull(presentationFailure))
                    }
                },
            )
            owner = accepted
            host.setupFlow = accepted
            host.setupScope = scope
            host.setupReceipt = null
            host.setupReceiptSavingRevision = null
            host.setupReceiptCanAwaitCompletion = false
            result.success(accepted.snapshot())
        } catch (error: Exception) {
            report(Result.failure(VaultFailure(AndroidVaultStore.failureCode(error))))
        } finally { host.recoveryStarting = false }
    }

    private fun setupCallFailure(result: MethodChannel.Result, error: Throwable) {
        val code = (error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
        result.error(androidVaultChannelCode(code), "Setup is unavailable now.", null)
    }

    internal fun handleSetupFlow(command: String, arguments: Any?, result: MethodChannel.Result) {
        val request = SetupFlowRequest.parse(command, arguments)
        if (request == null) {
            result.error("invalid_argument", "Invalid setup request.", null)
            return
        }
        if (command != "beginSetupFlow") {
            val owner = host.setupFlow?.takeIf { it.matches(request) }
            val receipt = host.setupReceipt?.takeIf { it["id"] == request.id && it["generation"] == request.generation }
            try {
                when (command) {
                    "readSetupFlow" -> result.success(owner?.snapshot() ?: receipt ?: SetupFlowRequest.absent(request))
                    "awaitSetupTermination" -> if (owner != null) owner.awaitTermination(request, result::success)
                        else result.success(receipt ?: SetupFlowRequest.absent(request))
                    "awaitSetupCompletion" -> when {
                        owner != null -> owner.awaitCompletion(request, result::success)
                        receipt == null -> result.success(SetupFlowRequest.absent(request))
                        !host.setupReceiptCanAwaitCompletion -> throw VaultFailure(VaultFailureCode.CANCELLED)
                        request.revision == receipt["revision"] || request.revision == host.setupReceiptSavingRevision -> result.success(receipt)
                        else -> throw VaultFailure(VaultFailureCode.CANCELLED)
                    }
                    "cancelSetupFlow" -> if (owner != null) owner.cancel(VaultFailureCode.CANCELLED, result::success)
                        else result.success(receipt ?: SetupFlowRequest.absent(request))
                    "continueSetupFlow" -> {
                        if (!host.isForeground) throw VaultFailure(VaultFailureCode.INACTIVE)
                        // A focus-only transient cover has no onPause. Refuse before
                        // changing the parent, so Flutter pauses and keeps the step.
                        if (request.action != "resumeDisplay" && (!host.nativeWindowFocused || host.appPrivacyCover.held))
                            throw VaultFailure(VaultFailureCode.INACTIVE)
                        val parent = owner ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                        if (parent.displaySuspended && request.action != "resumeDisplay") throw VaultFailure(VaultFailureCode.INACTIVE)
                        val scope = host.setupScope?.takeIf { host.nativeScope === it && it.owner.isCurrent }
                            ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                        if (request.action == "resumeDisplay") {
                            if (host.wordDisplay?.isTerminal == false || host.wordDisplay?.cleanupUncertain == true ||
                                parent.quizAdvancePending || activity.recoveryCustodyFault() || !host.screenIsInteractive() || !host.nativeWindowFocused)
                                throw VaultFailure(VaultFailureCode.INACTIVE)
                            parent.continueFlow(request, result::success)
                            return
                        }
                        val admission = result as? CredentialOperationAdmission ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                        parent.continueFlow(request, result::success, admitted = {
                            scope.credential = admission.admit(
                                { host.setupFlow === parent && host.nativeScope === scope && scope.owner.isCurrent },
                                { if (host.setupFlow === parent) parent.cancel(VaultFailureCode.CANCELLED) })
                        })
                    }
                }
            } catch (error: Exception) { setupCallFailure(result, error) }
            return
        }
        when {
            !host.isForeground -> { setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE)); return }
            activity.recoveryCustodyFault() -> { setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE)); return }
            host.setupBeginPending || host.setupFlow != null || activity.recoveryCustodyBusy() -> {
                setupCallFailure(result, VaultFailure(VaultFailureCode.BUSY)); return
            }
        }
        host.setupBeginPending = true
        val engine = host.credentialFlutterEngine
        val ticket = activity.rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        host.probeExecutor.execute {
            val inventory = runCatching { activity.inspectNativeInventory() }
            activity.runOnUiThread {
                host.setupBeginPending = false
                when {
                    activity.recoveryCustodyFault() -> setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE))
                    host.credentialFlutterEngine !== engine -> setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE))
                    !host.isForeground || !activity.rustAdmission.isCurrent(ticket) || storageTicket == null ||
                        !AndroidVaultStorageGate.process.isObservationCurrent(storageTicket) ->
                        setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE))
                    host.setupFlow != null || activity.recoveryCustodyBusy() -> setupCallFailure(result, VaultFailure(VaultFailureCode.BUSY))
                    inventory.getOrNull()?.state !in setOf(VaultInventoryState.EMPTY, VaultInventoryState.LOCKED) ->
                        setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE))
                    else -> activity.admitSetupFlow(request, result)
                }
            }
        }
    }

    private fun recordSetupCompletion(mode: AndroidRecoverySession.Mode) {
        val ticket = activity.captureSecurityLogTicket() ?: return
        if (!ticket.hidden) WalletSecurityLog.forApp(activity).record(ticket,
            if (mode == AndroidRecoverySession.Mode.CREATE) SecurityEventKind.CREATED else SecurityEventKind.RESTORED) {
            activity.securityLogWorkerCurrent(ticket)
        }
    }
}
