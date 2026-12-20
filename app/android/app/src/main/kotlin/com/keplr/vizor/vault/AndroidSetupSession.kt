package com.keplr.vizor.vault

import android.os.SystemClock
import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicLong

/** Setup, recovery and word-channel operations share the Activity's exact lifecycle owners. */
internal class AndroidSetupSession(private val activity: MainActivity, private val host: Host) {
    interface Host {
        val nativeScope: NativeScope?
        val isForeground: Boolean
        val custodyFault: Boolean
        val credentialFlutterEngine: FlutterEngine?
        val nativeWindowFocused: Boolean
        val wordCoverHeld: Boolean
        val probeExecutor: Executor
        val idlePreferences: AndroidIdlePreferenceController
        val privateWorkEffects: PrivateWorkEffects
        val appPrivacyCover: AppPrivacyCover
        var pendingSetupInterruption: RecoverySetupInterruption?
        var wordDisplay: WordDisplayOwner?
        var phraseAuthorizationReady: (() -> Unit)?
        var extraWordInput: ExtraWordRelay?
        var additionFlow: AdditionRelay?
        var phraseStarting: Boolean
        var phraseFault: Boolean
        var recoveryStarting: Boolean
        var recoveryFault: Boolean
        var setupFlow: SetupFlowRelay?
        var setupScope: NativeScope?
        var setupReceipt: Map<String, Any>?
        var setupReceiptSavingRevision: Long?
        var setupReceiptCanAwaitCompletion: Boolean
        var setupBeginPending: Boolean
        fun screenIsInteractive(): Boolean
        fun setupFacts(): Int
        fun credentialFacts(): Int
        fun credentialClock(): ByteArray
        fun credentialReadRoot(profile: AndroidVaultProfile?): ByteArray
        fun credentialWorker(block: () -> Unit)
        fun applyNativeResult(result: LifecycleResult): LifecycleResult
        fun credentialSchedule(delayMs: Long, block: () -> Unit): AutoCloseable
        fun credentialWake()
        fun setupLifecycleEvent(event: Int, ticket: Long, facts: Int): LifecycleResult
        fun custodyMarkFault()
        fun wakeLifecycle()
        fun requestCloseHidden(reply: (Int) -> Unit)
        fun wordBorrowSettled()
        fun onNativeCredentialChanged()
        fun reserveScope(kind: ScopeKind, id: String, purpose: Admit = Admit.START): NativeScope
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
                } else {
                    val overlay = host.extraWordInput?.takeIf { it.id == id }
                    if (overlay != null) {
                        overlay.closeWallet { cleanup, reply ->
                            if (reply == LifecycleReply.BUSY)
                                result.error("vault_busy", "Vault closure is unavailable now.", null)
                            else if (cleanup.isFailure) result.error("vault_storage", "Vault closure was not confirmed.", null)
                            else result.success(mapOf(
                                "version" to 1, "id" to id,
                                "status" to if (reply == LifecycleReply.CLOSED) "closed" else "absent",
                            ))
                        }
                    } else closePlainWallet(id, result)
                }
            }
            "beginSetupFlow", "continueSetupFlow", "readSetupFlow", "cancelSetupFlow", "awaitSetupCompletion", "awaitSetupTermination" -> {
                handleSetupFlow(call.method, call.arguments, result)
            }
            else -> return false
        }
        return true
    }

    private fun closePlainWallet(id: String, result: MethodChannel.Result) {
        val scope = try { host.reserveScope(ScopeKind.PASSPHRASE, id, Admit.CLOSE) }
        catch (error: Exception) {
            result.error(androidVaultChannelCode(AndroidVaultStore.failureCode(error)), "Vault closure is unavailable now.", null)
            return
        }
        scope.committed = true
        // The Rust extra-word close entry owns the one session close path even
        // when no input flow remains on this ticket.
        val ticket = scope.owner.privateWork?.ticket ?: 1L
        val opened = runCatching { NativeBridge.extraWordClose(ticket, SystemClock.elapsedRealtime()) }.getOrNull()
        val decoded = opened?.let(::decodeLifecycle) ?: LifecycleResult.lost
        host.applyNativeResult(decoded)
        if (decoded.reply == LifecycleReply.NOT_OPEN || decoded.reply == LifecycleReply.CLOSED) {
            val closed = decoded.reply == LifecycleReply.CLOSED
            host.finishScope(scope, true) {
                result.success(mapOf("version" to 1, "id" to id, "status" to if (closed) "closed" else "absent"))
            }
            return
        }
        host.requestCloseHidden { reply ->
            val closed = reply == LifecycleReply.CLOSED
            val ok = reply == LifecycleReply.CLOSED || reply == LifecycleReply.NOT_OPEN
            host.finishScope(scope, ok) {
                if (!ok) result.error("vault_storage", "Vault closure was not confirmed.", null)
                else result.success(mapOf("version" to 1, "id" to id, "status" to if (closed) "closed" else "absent"))
            }
        }
    }

    fun interruptWords() {
        host.extraWordInput?.let { extra -> extra.onLifecycleInterrupt() }
        if (host.setupFlow?.snapshot()?.get("phase") == SetupBackupPhase.RESTORE_INPUT.wire) interruptSetupFlow()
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
        activity.admissionRefusal(Admit.START)?.let {
            result.error(androidVaultChannelCode(it), "Wallet lock is unavailable now.", null)
            return
        }
        val id = java.util.UUID.randomUUID().toString()
        val scope = try { host.reserveScope(ScopeKind.WALLET, id) }
        catch (error: Exception) {
            result.error(
                androidVaultChannelCode(AndroidVaultStore.failureCode(error)),
                "Wallet lock is unavailable now.",
                null,
            )
            return
        }
        val engine = host.credentialFlutterEngine
        val startup = activity.rustAdmission.ticket()
        if (host.credentialFlutterEngine !== engine || !host.isForeground || host.nativeScope !== scope ||
            !scope.owner.isCurrent || !activity.rustAdmission.isCurrent(startup)) {
            host.finishScope(scope, true) {
                result.error("vault_inactive", "Recovery was interrupted.", null)
            }
            return
        }
        scope.committed = true
        val relay = AdditionRelay(activity, host, scope, painted, { })
        host.additionFlow = relay
        try { relay.begin(result) }
        catch (error: Exception) {
            if (host.additionFlow === relay) host.additionFlow = null
            host.finishScope(scope, true) {
                result.error(
                    androidVaultChannelCode(AndroidVaultStore.failureCode(error)),
                    "Wallet lock is unavailable now.",
                    null,
                )
            }
        }
    }

    fun interruptSetupFlow() {
        host.setupFlow?.onLifecycleInterrupt()
    }

    /** Admission and its exact storage owner survive the public Flutter Lock page. */
    fun admitSetupFlow(request: SetupFlowRequest, result: MethodChannel.Result) {
        val engine = host.credentialFlutterEngine
        val launch = checkNotNull(request.launch)
        val mode = launch.mode
        val profile = launch.profile
        val scope = try { host.reserveScope(ScopeKind.RECOVERY, java.util.UUID.randomUUID().toString()) }
        catch (error: Exception) { setupCallFailure(result, error); return }
        val admissionTicket = activity.rustAdmission.ticket()
        host.recoveryStarting = true
        var relay: SetupFlowRelay? = null
        try {
            if (host.credentialFlutterEngine !== engine || !host.isForeground ||
                host.nativeScope !== scope || !scope.owner.isCurrent ||
                !activity.rustAdmission.isCurrent(admissionTicket) || activity.isDestroyed) {
                throw VaultFailure(VaultFailureCode.INACTIVE)
            }
            scope.committed = true
            val setupWork = host.bindScopeWork(scope, PrivateWorkCode.SETUP)
                ?: throw VaultFailure(VaultFailureCode.BUSY)
            if (!setupWork.phase(PrivateWorkPhase.RETAINED)) throw VaultFailure(VaultFailureCode.INACTIVE)
            val generation = generations.updateAndGet { if (it == Long.MAX_VALUE) 1L else it + 1 }
            val accepted = SetupFlowRelay(activity, host, request.id, generation, mode, profile, scope, setupWork)
            relay = accepted
            host.setupFlow = accepted
            host.setupScope = scope
            host.setupReceipt = null
            host.setupReceiptSavingRevision = null
            host.setupReceiptCanAwaitCompletion = false
            host.recoveryStarting = false
            accepted.begin(result)
        } catch (error: Exception) {
            host.recoveryStarting = false
            if (relay != null && host.setupFlow === relay) { host.setupFlow = null; host.setupScope = null }
            val verified = verifiedCustodyCleanup(Result.failure<Unit>(error), activity.recoveryCustodyFault())
            host.finishScope(scope, verified) {
                setupCallFailure(result, error)
            }
        }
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
                    "awaitSetupTermination" -> if (owner != null) owner.awaitTermination { result.success(it) }
                        else result.success(receipt ?: SetupFlowRequest.absent(request))
                    "awaitSetupCompletion" -> when {
                        owner != null -> {
                            if (owner.savingRevision == null || request.revision != owner.savingRevision ||
                                !owner.isSaving)
                                throw VaultFailure(VaultFailureCode.CANCELLED)
                            owner.awaitCompletion { result.success(it) }
                        }
                        receipt == null -> result.success(SetupFlowRequest.absent(request))
                        !host.setupReceiptCanAwaitCompletion -> throw VaultFailure(VaultFailureCode.CANCELLED)
                        request.revision == receipt["revision"] || request.revision == host.setupReceiptSavingRevision -> result.success(receipt)
                        else -> throw VaultFailure(VaultFailureCode.CANCELLED)
                    }
                    "cancelSetupFlow" -> if (owner != null) owner.cancelFlow { result.success(it) }
                        else result.success(receipt ?: SetupFlowRequest.absent(request))
                    "continueSetupFlow" -> {
                        if (!host.isForeground) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (request.action != "resumeDisplay" && (!host.nativeWindowFocused || host.appPrivacyCover.held))
                            throw VaultFailure(VaultFailureCode.INACTIVE)
                        val parent = owner ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                        if (parent.displaySuspended && request.action != "resumeDisplay")
                            throw VaultFailure(VaultFailureCode.INACTIVE)
                        val scope = host.setupScope?.takeIf { host.nativeScope === it && it.owner.isCurrent }
                            ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                        if (request.action == "resumeDisplay") {
                            if (activity.recoveryCustodyFault() || !host.screenIsInteractive() || !host.nativeWindowFocused)
                                throw VaultFailure(VaultFailureCode.INACTIVE)
                        }
                        parent.continueFlow(request, result)
                    }
                }
            } catch (error: Exception) { setupCallFailure(result, error) }
            return
        }
        activity.admissionRefusal(Admit.START)?.let { setupCallFailure(result, VaultFailure(it)); return }
        host.setupBeginPending = true
        val engine = host.credentialFlutterEngine
        val ticket = activity.rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        host.probeExecutor.execute {
            val inventory = runCatching { activity.inspectNativeInventory() }
            activity.runOnUiThread {
                host.setupBeginPending = false
                val refusal = activity.admissionRefusal(Admit.START)
                when {
                    refusal == VaultFailureCode.STORAGE -> setupCallFailure(result, VaultFailure(refusal))
                    host.credentialFlutterEngine !== engine || !activity.rustAdmission.isCurrent(ticket) || storageTicket == null ||
                        !AndroidVaultStorageGate.process.isObservationCurrent(storageTicket) ->
                        setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE))
                    refusal != null -> setupCallFailure(result, VaultFailure(refusal))
                    inventory.getOrNull()?.state !in setOf(VaultInventoryState.EMPTY, VaultInventoryState.LOCKED) ->
                        setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE))
                    else -> activity.admitSetupFlow(request, result)
                }
            }
        }
    }

    fun onScopeRetired(scope: NativeScope, reason: PrivateWorkRetirement) {
        when (scope.kind) {
            ScopeKind.RECOVERY -> {
                if (host.setupScope === scope) {
                    val relay = host.setupFlow
                    if (relay == null) host.finishScope(scope, reason != PrivateWorkRetirement.UNKNOWN)
                    else if (reason == PrivateWorkRetirement.UNKNOWN) relay.onOwnerFault()
                    else relay.onNativeChanged()
                }
            }
            ScopeKind.PASSPHRASE -> host.extraWordInput?.onScopeRetired(reason)
            ScopeKind.WALLET -> host.additionFlow?.onScopeRetired(reason)
            else -> Unit
        }
    }

    fun onLifecycleOwnersEnd() {
        host.extraWordInput?.onLifecycleEnd()
        host.additionFlow?.onLifecycleEnd()
        host.setupFlow?.onLifecycleEnd()
    }

    fun dispatchNativeOwnerEffects(owner: Int) {
        when (owner) {
            DirtyOwner.SETUP -> host.setupFlow?.onNativeChanged()
            DirtyOwner.EXTRA_WORD -> host.extraWordInput?.onNativeChanged()
            DirtyOwner.ADDITION -> host.additionFlow?.onNativeChanged()
        }
    }

    fun dispatchNativeCredentialChanged() {
        host.onNativeCredentialChanged()
    }

    private companion object {
        val generations = AtomicLong(0)
    }
}
