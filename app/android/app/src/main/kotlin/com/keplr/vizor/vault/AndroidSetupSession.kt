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

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "launchPhraseView" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid phrase viewing request.", null)
                else presentPhrase(id, result as? CredentialOperationAdmission) { outcome -> deliverPhraseViewResult(id, outcome, result) }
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

    fun receiveInput(flutterEngine: FlutterEngine, method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        if (method.startsWith("extraWord.")) receiveExtraWordInput(method, arguments, reply)
        else receiveRecoveryInput(flutterEngine, method, arguments, reply)
    }

    fun receiveDisplay(flutterEngine: Any, method: String, request: WordDisplayRequest, reply: (WordDisplayReply) -> Unit) {
        if (method == "wordDisplay.setup.advance" || method == "quizDisplay.setup.choose")
            receiveSetupDisplay(flutterEngine, method, request, reply)
        else {
            val owner = host.wordDisplay
            if (request.setup && host.setupFlow?.snapshot()?.get("phase") == SetupBackupPhase.QUIZ_READY.wire)
                reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ))
            else if (owner == null) reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ))
            else owner.receive(flutterEngine, request, method.endsWith(".consume"), reply)
        }
    }

    private fun receiveExtraWordInput(method: String, arguments: Any?, reply: (Map<String, Any?>) -> Unit) {
        val fields = arguments as? Map<*, *>
        val id = fields?.get("id") as? String ?: "0".repeat(64)
        val keys = if (method == "extraWord.submit") setOf("version", "id", "token", "primary", "confirmation")
            else setOf("version", "id")
        fun fail(code: VaultFailureCode) = reply(ExtraWordInputOwner.failure(id, VaultFailure(code)))
        if (fields == null || fields.keys != keys || fields["version"] != 1 || !CredentialOperationProtocol.operation(id)) {
            fail(VaultFailureCode.STORAGE); return
        }
        if (method == "extraWord.begin") {
            when {
                !host.isForeground || !host.screenIsInteractive() -> { fail(VaultFailureCode.INACTIVE); return }
                host.appPrivacyCover.held -> { fail(VaultFailureCode.UNAVAILABLE); return }
                host.custodyFault -> { fail(VaultFailureCode.STORAGE); return }
                host.custodyBusy || host.extraWordInput?.hasWork == true -> { fail(VaultFailureCode.BUSY); return }
            }
            val scope = try { host.reserveScope(ScopeKind.PASSPHRASE, id) }
                catch (error: Exception) { reply(ExtraWordInputOwner.failure(id, error)); return }
            var reported = false
            val owner = ExtraWordInputOwner(id, activity.nativeVault, { host.isForeground && host.screenIsInteractive() }) { outcome ->
                if (!reported) {
                    reported = true
                    host.finishScope(scope, verifiedCustodyCleanup(outcome, activity.nativeVault.hasCleanupFault)) {
                        host.appPrivacyCover.reconsiderSafety()
                    }
                }
            }
            host.extraWordInput = owner
            scope.committed = true
            try { owner.begin(reply) }
            catch (error: Exception) {
                owner.close { reply(ExtraWordInputOwner.failure(id, error)) }
            }
            return
        }
        val owner = host.extraWordInput?.takeIf { it.id == id }
        if (owner == null) {
            if (method == "extraWord.cancel" && !host.custodyFault)
                reply(mapOf("version" to 1, "id" to id, "status" to "absent"))
            else fail(VaultFailureCode.CANCELLED)
            return
        }
        when (method) {
            "extraWord.submit" -> {
                if (host.appPrivacyCover.held) {
                    owner.close { fail(VaultFailureCode.INACTIVE) }
                } else owner.submit(fields, reply)
            }
            "extraWord.await" -> owner.awaitOpened(reply)
            "extraWord.cancel" -> {
                if (host.custodyFault) { fail(VaultFailureCode.STORAGE); return }
                owner.close { outcome ->
                    if (outcome.isFailure) fail(VaultFailureCode.STORAGE)
                    else reply(mapOf("version" to 1, "id" to id, "status" to "closed"))
                }
            }
            else -> fail(VaultFailureCode.STORAGE)
        }
    }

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
                        it.request.generation == current.generation }?.close(wordDisplayEnd(actual.exceptionOrNull()))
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
                        it.request.generation == current.generation }?.close(wordDisplayEnd(actual.exceptionOrNull()))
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
                                            installSetupWordDisplay(snapshot, scope, overlay, current)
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
                        if (host.wordDisplay?.borrowed == true || !wordDisplaySafe(checkNotNull(engine)))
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

    private fun receiveRecoveryInput(engine: Any, method: String, arguments: Any?,
        reply: (Map<String, Any?>) -> Unit) {
        val request = RecoveryInputRequest.parse(method, arguments)
        if (request == null) { reply(emptyMap()); return }
        fun failed(code: VaultFailureCode) = reply(request.reply("failed", mapOf("code" to
            if (code in setOf(VaultFailureCode.BUSY, VaultFailureCode.INACTIVE, VaultFailureCode.CANCELLED,
                VaultFailureCode.EXPIRED, VaultFailureCode.DENIED, VaultFailureCode.UNAVAILABLE))
                androidVaultChannelCode(code) else "vault_storage")))
        val parent = host.setupFlow
        val owner = host.recoveryOwner
        val scope = host.setupScope
        if (parent == null || owner == null || scope == null || parent.id != request.id ||
            parent.generation != request.generation) {
            if (method == "recoveryInput.cancel") reply(request.reply("absent"))
            else failed(VaultFailureCode.CANCELLED)
            return
        }
        val frame = parent.snapshot()
        if (frame["phase"] != SetupBackupPhase.RESTORE_INPUT.wire || frame["revision"] != request.revision ||
            parent.isTerminal || host.credentialFlutterEngine !== engine || host.nativeScope !== scope || !scope.owner.isCurrent) {
            failed(VaultFailureCode.CANCELLED); return
        }
        try {
            if (method == "recoveryInput.cancel") {
                reply(request.reply(if (owner.cancelInput(request.operation)) "closed" else "absent"))
                return
            }
            if (activity.recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
            if (!wordDisplaySafe(engine)) throw VaultFailure(VaultFailureCode.INACTIVE)
            when (method) {
                "recoveryInput.begin" -> reply(request.reply("input", mapOf("token" to owner.beginInput(request.operation))))
                "recoveryInput.submit" -> {
                    val accepted = owner.submitInput(request.operation, checkNotNull(request.token), checkNotNull(request.indices))
                    reply(request.reply(if (accepted) "accepted" else "invalidWords"))
                }
            }
        } catch (error: Exception) { failed(AndroidVaultStore.failureCode(error)) }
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

    private fun installSetupWordDisplay(snapshot: Map<String, Any>, scope: NativeScope,
        overlay: AndroidRecoveryOwner, parent: SetupFlowOwner) {
        if (host.wordDisplay?.isTerminal == false) throw VaultFailure(VaultFailureCode.BUSY)
        val engine = host.credentialFlutterEngine ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        val quiz = snapshot["phase"] == SetupBackupPhase.QUIZ_READY.wire
        val request = WordDisplayRequest(parent.id, parent.generation, snapshot["revision"] as Long,
            if (quiz) snapshot["round"] as Int else null)
        lateinit var display: WordDisplayOwner
        display = WordDisplayOwner(host.privateWorkEffects, request, engine,
            admission = {
                val current = parent.snapshot()
                when {
                    host.setupFlow !== parent || host.setupScope !== scope || host.nativeScope !== scope || !scope.owner.isCurrent ||
                        host.wordDisplay !== display || parent.isTerminal || current["phase"] != (if (quiz) "quizReady" else "wordsReady") ||
                        current["revision"] != request.revision -> WordDisplayFailure.STALE_READ
                    activity.recoveryCustodyFault() -> WordDisplayFailure.CLEANUP_UNCERTAIN
                    !wordDisplaySafe(engine) -> WordDisplayFailure.INACTIVE
                    else -> null
                }
            }, read = { reply ->
                parent.displayReadStarted(request)
                if (quiz) host.idlePreferences.beginSecret(parent)
                if (!quiz) host.idlePreferences.beginSecret(display)
                reply(runCatching { if (quiz) overlay.consumePublicQuiz(request) else overlay.consumePublicWords(request) }
                    .onFailure { if (quiz) parent.recordQuizFailure((it as? VaultFailure)?.code) })
            },
            closeNative = { reason, done ->
                if (reason == WordDisplayEnd.SUSPENDED) {
                    parent.suspendDisplay()
                    val clean = runCatching(overlay::suspendDisplay).isSuccess
                    host.idlePreferences.endSecret(display)
                    host.idlePreferences.endSecret(parent)
                    done(clean)
                    if (!clean) parent.cancel(VaultFailureCode.STORAGE)
                    return@WordDisplayOwner
                }
                if (quiz) {
                    // The read's own indices were wiped after synchronous packet encoding.
                    // Do not erase the successor that Rust prepared during choose.
                    if (reason != WordDisplayEnd.CONTINUED) parent.recordQuizCleanup(reason, true)
                    done(true)
                    if (reason != WordDisplayEnd.CONTINUED) parent.cancel(if (reason == WordDisplayEnd.CANCELLED)
                        VaultFailureCode.CANCELLED else if (reason == WordDisplayEnd.EXPIRED) VaultFailureCode.EXPIRED
                        else VaultFailureCode.RECOVERY_INTERRUPTED)
                    return@WordDisplayOwner
                }
                val erased = runCatching(overlay::clearPublicWords).isSuccess
                if (!erased) host.recoveryFault = true
                if (parent.quizProtected && !erased) {
                    parent.recordQuizCleanup(WordDisplayEnd.INTERRUPTED, false)
                    host.idlePreferences.endSecret(display)
                    done(false)
                    parent.cancel(VaultFailureCode.STORAGE)
                    return@WordDisplayOwner
                }
                if (reason == WordDisplayEnd.CONTINUED && erased) {
                    host.idlePreferences.endSecret(display)
                    done(true)
                }
                else parent.cancel(if (reason == WordDisplayEnd.EXPIRED) VaultFailureCode.EXPIRED
                    else if (reason == WordDisplayEnd.CANCELLED) VaultFailureCode.CANCELLED
                    else VaultFailureCode.RECOVERY_INTERRUPTED) {
                    host.idlePreferences.endSecret(display)
                    done(erased && !host.recoveryFault && !activity.nativeVault.hasCleanupFault && it["code"] != "vault_storage")
                }
            }, settled = ::wordBorrowSettled)
        host.wordDisplay = display
        if (quiz) display.receive(engine, request, false) { ended ->
            if (ended is WordDisplayReply.Failed) parent.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
        }
    }

    private fun receiveSetupDisplay(engine: Any, method: String, request: WordDisplayRequest,
        reply: (WordDisplayReply) -> Unit) {
        val identity = request.copy(slot = null)
        fun reject(code: WordDisplayFailure) = reply(WordDisplayReply.Failed(identity, code))
        val parent = host.setupFlow
        val scope = host.setupScope
        val overlay = host.recoveryOwner
        if (parent == null || scope == null || overlay == null || request.id != parent.id || request.generation != parent.generation) {
            reject(WordDisplayFailure.STALE_READ); return
        }
        parent.displayFailure(identity)?.let { reject(it); return }
        if (host.nativeScope !== scope || !scope.owner.isCurrent || activity.recoveryCustodyFault()) {
            reject(WordDisplayFailure.CLEANUP_UNCERTAIN); return
        }
        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
        if (parent.quizAdvancePending) { reject(WordDisplayFailure.BUSY); return }
        val display = host.wordDisplay
        try {
            if (method == "quizDisplay.setup.choose") {
                if (request.round == null || request.slot == null) { reject(WordDisplayFailure.INVALID_REQUEST); return }
                if (display?.request != identity || !display.delivered || parent.quizReadAnswered) {
                    reject(WordDisplayFailure.STALE_READ); return
                }
                parent.reserveQuizAnswer(identity)
                overlay.choosePublicQuiz(overlay.quizGeneration, request.slot - 1)
                reply(WordDisplayReply.Answered(identity, !overlay.quizWrong, overlay.quizTriesLeft))
            } else if (request.round == null) {
                if (display?.request != identity || !display.delivered || parent.quizProtected || !parent.hasTerminationObserver) {
                    reject(WordDisplayFailure.STALE_READ); return
                }
                parent.protectQuizBeforeWordsRelease(identity)
                host.idlePreferences.beginSecret(parent)
                display.close(WordDisplayEnd.CONTINUED) { clean ->
                    if (clean && host.setupFlow === parent && !parent.isTerminal) parent.wordsReleased(identity)
                    else parent.cancel(VaultFailureCode.STORAGE)
                    reply(WordDisplayReply.Retired(identity, !clean))
                }
            } else {
                if (!parent.hasTerminationObserver || !parent.quizProtected) { reject(WordDisplayFailure.STALE_READ); return }
                val first = display?.request != identity && display?.isTerminal != false
                if (!first && (display?.request != identity || !display.delivered || !parent.quizReadAnswered)) {
                    reject(WordDisplayFailure.STALE_READ); return
                }
                parent.beginQuizAdvance(identity)
                fun advance(clean: Boolean) {
                    try {
                        if (!clean) {
                            parent.cancel(VaultFailureCode.STORAGE)
                            reject(WordDisplayFailure.CLEANUP_UNCERTAIN); return
                        }
                        if (host.setupFlow !== parent) { reject(WordDisplayFailure.STALE_READ); return }
                        parent.displayFailure(identity)?.let { reject(it); return }
                        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
                        if (!first) overlay.advancePublicQuiz()
                        // Public publication can synchronously install the global cover and
                        // retire this parent. Never deliver or install its successor after that.
                        if (host.setupFlow !== parent || parent.isTerminal || host.nativeScope !== scope ||
                            !scope.owner.isCurrent) {
                            reject(WordDisplayFailure.STALE_READ); return
                        }
                        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
                        val snapshot = parent.snapshot()
                        if (snapshot["phase"] == SetupBackupPhase.QUIZ_READY.wire) {
                            installSetupWordDisplay(snapshot, scope, overlay, parent)
                            val successor = checkNotNull(host.wordDisplay)
                            successor.receive(engine, successor.request, true, reply)
                        } else {
                            check(snapshot["phase"] in setOf(SetupBackupPhase.CONFIRMED.wire, SetupBackupPhase.EXHAUSTED.wire))
                            host.idlePreferences.endSecret(parent)
                            reply(WordDisplayReply.Advanced(WordDisplayRequest(parent.id, parent.generation,
                                snapshot["revision"] as Long), if (snapshot["phase"] == SetupBackupPhase.CONFIRMED.wire)
                                SetupBackupPhase.CONFIRMED else SetupBackupPhase.EXHAUSTED))
                        }
                    } finally { parent.endQuizAdvance() }
                }
                if (first) advance(true) else checkNotNull(display).close(WordDisplayEnd.CONTINUED, ::advance)
            }
        } catch (error: Exception) {
            parent.endQuizAdvance()
            parent.cancel(AndroidVaultStore.failureCode(error))
            reject(wordDisplayFailure(error))
        }
    }

    internal fun presentPhrase(id: String, admission: CredentialOperationAdmission? = null,
        completion: (Result<Unit>) -> Unit) {
        when {
            !host.isForeground -> { completion(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))); return }
            host.custodyFault -> { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
            host.custodyBusy -> { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        }
        val engine = host.credentialFlutterEngine
        if (admission == null || engine == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))); return
        }
        val scope = try { host.reserveScope(ScopeKind.PHRASE, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        val child = try { admission.admit(
            { host.nativeScope === scope && scope.owner.isCurrent && host.credentialFlutterEngine === engine },
            { if (host.nativeScope === scope) host.wordDisplay?.interrupt() })
        } catch (failure: Exception) { host.finishScope(scope, true) { completion(Result.failure(failure)) }; return }
        scope.credential = child
        scope.committed = true
        val request = WordDisplayRequest(id)
        val securityLogTicket = activity.captureSecurityLogTicket()
        var authorized = false
        lateinit var display: WordDisplayOwner
        display = WordDisplayOwner(host.privateWorkEffects, request, engine,
            admission = {
                when {
                    host.nativeScope !== scope || !scope.owner.isCurrent || host.wordDisplay !== display -> WordDisplayFailure.STALE_READ
                    !authorized -> WordDisplayFailure.DENIED
                    host.custodyFault -> WordDisplayFailure.CLEANUP_UNCERTAIN
                    !wordDisplaySafe(engine) -> WordDisplayFailure.INACTIVE
                    else -> null
                }
            },
            read = { reply ->
                host.idlePreferences.beginSecret(display)
                activity.nativeVault.consumePhrase(id) { result ->
                    reply(result.mapCatching { packet ->
                        val words = AndroidPhraseWords(checkNotNull(packet))
                        WordDisplayReply.Words(request, phraseDictionary, words::wordIndex, words::close,
                            published = {
                                securityLogTicket?.let { ticket ->
                                    WalletSecurityLog.forApp(activity).record(ticket, SecurityEventKind.PHRASE_VIEWED) {
                                        activity.securityLogWorkerCurrent(ticket)
                                    }
                                }
                            })
                    })
                }
            },
            closeNative = { _, done ->
                if (host.wordDisplay === display) host.phraseAuthorizationReady = null
                activity.nativeVault.closePhrase(id) { cleanup ->
                    val clean = cleanup.isSuccess && !host.custodyFault
                    if (!clean) host.phraseFault = true
                    host.finishScope(scope, clean) { host.idlePreferences.endSecret(display); done(clean) }
                }
            }, settled = ::wordBorrowSettled)
        host.wordDisplay = display
        host.phraseStarting = true
        try {
            activity.nativeVault.revealPhrase(id, android.os.SystemClock.elapsedRealtime() + 120_000,
                { failure -> display.close(wordDisplayEnd(failure)) },
                { publish -> awaitPhrasePrivacy(engine, display) { authorized = true; publish() } }) { result ->
                if (result.isFailure) {
                    if (!child.completedSuccessfully) completion(result.map { Unit })
                    display.close(wordDisplayEnd(result.exceptionOrNull()))
                }
            }
        } catch (error: Exception) {
            if (!child.completedSuccessfully) completion(Result.failure(error))
            display.close(wordDisplayEnd(error))
        } finally { host.phraseStarting = false }
    }

    private val phraseDictionary by lazy { consumeRecoveryDictionary(NativeBridge.vaultDictionary()) }
    private fun wordDisplaySafe(engine: Any) = host.credentialFlutterEngine === engine && host.isForeground && host.nativeWindowFocused &&
        host.screenIsInteractive() && !activity.isDestroyed && !activity.isFinishing && activity.window.decorView.isAttachedToWindow && !host.appPrivacyCover.held
    private fun awaitPhrasePrivacy(engine: Any, display: WordDisplayOwner, publish: () -> Unit) {
        if (host.credentialFlutterEngine !== engine || host.wordDisplay !== display || display.isTerminal)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        // The coordinator keeps its original grant, selected owner, deadline and timer.
        host.phraseAuthorizationReady = {
            if (host.wordDisplay === display && !display.isTerminal && !host.custodyFault && wordDisplaySafe(engine)) {
                host.phraseAuthorizationReady = null
                val root = host.nativeScope?.takeIf { it.kind == ScopeKind.PHRASE && it.id == display.request.id }?.owner
                if (root?.privateWork?.phase(PrivateWorkPhase.PRIVATE) == true) publish()
            }
        }
        host.phraseAuthorizationReady?.invoke()
    }
    private fun wordBorrowSettled(clean: Boolean) {
        if (!clean) host.appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
        host.appPrivacyCover.wordBorrowSettled()
    }
    private fun wordDisplayEnd(error: Throwable?): WordDisplayEnd = when ((error as? VaultFailure)?.code) {
        VaultFailureCode.EXPIRED -> WordDisplayEnd.EXPIRED
        VaultFailureCode.CANCELLED -> WordDisplayEnd.CANCELLED
        else -> WordDisplayEnd.INTERRUPTED
    }
}
