package com.keplr.vizor.vault

import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Coordinates wallet entry, authenticated actions and retirement on one Activity.
 * Rust owns session transitions. The Activity keeps its live scopes and presenters.
 */
internal sealed class AndroidWalletSession(protected val activity: MainActivity) {
    protected abstract var nativeScope: NativeScope?
    protected abstract var pendingSetupInterruption: RecoverySetupInterruption?
    protected abstract val setupScope: NativeScope?
    protected abstract val accountChannel: MethodChannel?
    protected abstract val probeExecutor: java.util.concurrent.ExecutorService
    protected abstract var sessionLockTask: SessionSelection.Lease?
    protected abstract var lifecycleLockForegroundRetryPending: Boolean
    protected abstract val requestKeepAwake: AndroidRequestKeepAwakeController
    protected abstract val qrPresentation: QrPresentationController
    protected abstract val privateWorkEffects: PrivateWorkEffects
    protected abstract val recoveryOwner: AndroidRecoveryOwner?
    protected abstract var walletFlow: AndroidWalletFlow?
    protected abstract var walletFlowId: String?
    protected abstract var walletFlowKind: Int?
    protected abstract var biometricConfiguration: BiometricConfigurationOwner<NativeScope>?
    protected abstract var vaultInspectEpoch: Long
    protected abstract val wordDisplay: WordDisplayOwner?
    protected abstract val extraWordInput: ExtraWordInputOwner?
    protected abstract val phraseStarting: Boolean
    protected abstract val recoveryStarting: Boolean
    protected abstract var recoveryFault: Boolean
    protected abstract var accountRevealId: String?
    protected abstract var accountObservation: AccountRevealObservationOwner?
    protected abstract var accountDisplayId: String?
    protected abstract val accountHandler: android.os.Handler
    protected abstract val biometricFlow: BiometricConfigurationFlow<NativeScope>
    protected abstract val custodyFault: Boolean
    protected abstract val custodyBusy: Boolean
    protected abstract val isForeground: Boolean
    protected abstract val cameraPermission: AndroidCameraPermissionGate
    protected abstract var retiredPasscodeChangeId: String?
    protected abstract val setupFlow: SetupFlowOwner?
    protected abstract val setupBeginPending: Boolean
    protected abstract val credentialFlutterEngine: FlutterEngine?
    protected abstract val credentialOperations: CredentialOperationRegistry?
    protected abstract val credentialOperationChannel: CredentialOperationChannel?
    protected abstract val launchDrawHold: LaunchDrawHold?
    protected abstract var launchInventoryObserved: Boolean
    protected abstract val appPrivacyCover: AppPrivacyCover
    protected abstract val walletSettings: WalletSettingsChannel
    protected abstract fun retirePrivateForInactivity(preserveNativeVault: Boolean, stopped: Boolean): Unit
    protected abstract fun coverReviewDisplay(): Unit
    protected abstract fun cancelBiometricConfigurationForLifecycle(): Unit
    protected abstract fun randomPrivateId(): String

    private var lifecycleFenceAfterTaskPending = false
    // Exact executor reply fan-out only; Rust still owns admission and success.
    private val sessionLockWaiters = mutableMapOf<Long, MutableList<(SessionTransitionResult) -> Unit>>()
    private var sessionLockReply: Pair<Long, SessionTransitionResult>? = null
    private var sessionDeliveryFailed = false

    fun reserveScope(kind: ScopeKind, id: String, preserveSetupInterruption: Boolean = false): NativeScope {
        activity.sessionSelection.requireAdmission()
        if (nativeScope != null) throw VaultFailure(VaultFailureCode.BUSY)
        if (!preserveSetupInterruption) pendingSetupInterruption = null
        val generation = ScanCaptureRootGeneration.next()
        return NativeScope(kind, id, AndroidVaultStorageGate.process.reserveOwner(), generation).also {
            nativeScope = it
            val workKind = when (kind) {
                ScopeKind.SHARED_SPEND -> RustPrivateWork.SIGNING_ROUND
                ScopeKind.UNIFIED -> RustPrivateWork.UNIFIED_SCAN
                ScopeKind.ACCOUNT, ScopeKind.PHRASE -> RustPrivateWork.CREDENTIAL
                // Empty-store bootstrap Lock must finish before the new setup registration.
                ScopeKind.RECOVERY -> null
                ScopeKind.ADDRESS -> RustPrivateWork.ADDRESS_SCAN
                ScopeKind.WALLET, ScopeKind.NETWORK, ScopeKind.PASSPHRASE -> RustPrivateWork.CREDENTIAL
                else -> null
            }
            if (workKind != null && bindScopeWork(it, workKind) == null) {
                it.owner.close()
                if (nativeScope === it) nativeScope = null
                throw VaultFailure(VaultFailureCode.BUSY)
            }
        }
    }
    fun bindScopeWork(scope: NativeScope, workKind: Int): PrivateWorkRegistration? =
        privateWorkEffects.bind(workKind, scope.owner,
                dispatch = { task -> activity.runOnUiThread { task() } },
                protect = { appPrivacyCover.protectForOsTransition() },
                retire = { reason -> if (nativeScope === scope) when (scope.kind) {
                    ScopeKind.RECOVERY -> {
                        val parent = setupFlow?.takeIf { _ -> setupScope === scope }
                        if (parent == null) finishScope(scope, reason != PrivateWorkRetirement.UNKNOWN)
                        else parent.cancel(if (reason == PrivateWorkRetirement.UNKNOWN) VaultFailureCode.STORAGE
                            else VaultFailureCode.RECOVERY_INTERRUPTED)
                    }
                    ScopeKind.ACCOUNT -> {
                        coverAccountDisplay()
                        qrPresentation.revoke(scope.id)
                        accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to "account", "id" to scope.id))
                        if (accountRevealId == scope.id) {
                            accountRevealId = null
                            activity.nativeVault.cancel { cleanup -> finishScope(scope, cleanup.isSuccess) }
                        }
                    }
                    ScopeKind.PHRASE -> wordDisplay?.interrupt()
                    ScopeKind.WALLET, ScopeKind.NETWORK, ScopeKind.PASSPHRASE -> {
                        scope.credential?.retire(if (reason == PrivateWorkRetirement.LOCK) "lock" else "background")
                        if (scope.kind == ScopeKind.WALLET) {
                            walletFlow?.close()
                            if (biometricConfiguration?.scope === scope) cancelBiometricConfigurationForLifecycle()
                        } else if (scope.kind == ScopeKind.PASSPHRASE) extraWordInput?.close()
                    }
                    else -> activity.scanSession.interruptScanOwners()
                } })

    fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit = {}) {
        if (nativeScope !== scope) { runCatching(delivery); return }
        val capture = activity.scanSession.currentCapture?.takeIf { it.source.rootGeneration == scope.captureRootGeneration }
        if (capture != null && !capture.presentationReleased) {
            val clean = verified && !capture.hasCleanupFault
            scope.pendingFinish = scope.pendingFinish?.let { it && clean } ?: clean
            if (!clean) scope.owner.block()
            runCatching(delivery)
            return
        }
        // No original hidden ACK is evidence that a separate native image disappeared.
        if (!activity.frozenPreview.clear(scope.id) || !activity.frozenPreview.absent(scope.id)) { scope.owner.block(); return }
        // A selected cleanup may race the automatic delivery receipt. Retain
        // the same root until the unified close/drained-hidden barrier joins it.
        if (activity.unifiedScans.owns(scope.id)) {
            val selection = when (scope.kind) {
                ScopeKind.SHARED_SPEND -> "request"
                ScopeKind.ADDRESS -> "address"
                else -> null
            }
            if (selection != null && activity.unifiedScans.selectedClosed(scope.id, selection, verified)) {
                runCatching(delivery)
                return
            }
            if (!verified) scope.owner.block()
            runCatching(delivery)
            return
        }
        // This helper is terminal only: exact native cleanup and hidden ACK
        // already precede delivery. A lost terminal callback cannot revive them.
        // vaultInspect captures its follow-up observation ticket in delivery;
        // both this owner and its scope must be released before that callback.
        if (!verified) scope.owner.abandon() else scope.owner.close()
        if (nativeScope === scope) nativeScope = null
        val work = scope.owner.privateWork
        if (work == null) runCatching(delivery)
        else work.whenEnded { clean ->
            if (!clean) appPrivacyCover.protectForOsTransition()
            runCatching(delivery)
        }
    }
    fun finishScope(kind: ScopeKind, id: String, verified: Boolean, delivery: () -> Unit) {
        val scope = nativeScope?.takeIf { it.kind == kind && it.id == id }
        if (scope != null) finishScope(scope, verified, delivery) else delivery()
    }

    fun showWalletLockFailureGuidance() {
        launchDrawHold?.close()
        appPrivacyCover.safeReturn()
        if (credentialOperationChannel != null) publishSessionState()
    }

    fun sessionDeliveryDidFail() {
        if (sessionDeliveryFailed) return
        // Terminal transport binding failure, not a second session authority.
        // Latch before effects: cleanup can synchronously publish revocations.
        sessionDeliveryFailed = true
        AndroidVaultStorageGate.process.block()
        runCatching { activity.sessionPresentationDriver.snapshot(true) }
        runCatching { appPrivacyCover.protectForOsTransition() }
        runCatching { credentialOperations?.transportFailed() }
        runCatching { retirePrivateForInactivity(preserveNativeVault = false, stopped = true) }
        runCatching { lockWalletForLifecycle() }
    }
    fun publishSessionState(): Boolean {
        if (sessionDeliveryFailed) return false
        val snapshot = runCatching { activity.sessionPresentationDriver.snapshot(custodyFault) }.getOrNull()
        val delivered = snapshot != null && credentialOperationChannel?.sessionState(snapshot.fields()) == true
        if (!delivered) sessionDeliveryDidFail()
        return delivered && !sessionDeliveryFailed
    }

    fun publishSessionRetirement(publicFramePainted: Boolean = false) {
        if (!publicFramePainted || !isForeground || appPrivacyCover.held)
            appPrivacyCover.selectionTransition(selectionRetired = true)
        if (credentialOperationChannel != null) publishSessionState()
    }

    fun retryWalletLockOnForeground() {
        lifecycleLockForegroundRetryPending = activity.sessionSelection.isDraining() && !activity.sessionSelection.requiresExplicitLockRetry()
        if (lifecycleLockForegroundRetryPending) lockWalletForLifecycle()
    }

    fun shutdownLifecycleLockOwner() {
        lifecycleLockForegroundRetryPending = false
        lifecycleFenceAfterTaskPending = false
        sessionLockTask?.let(activity.sessionSelection::abandon)
        sessionLockTask = null
        probeExecutor.shutdownNow()
    }

    private fun settleSessionLockTask(lease: SessionSelection.Lease): Boolean {
        if (sessionLockTask?.id != lease.id) return false
        sessionLockTask = null
        if (lifecycleFenceAfterTaskPending) {
            lifecycleFenceAfterTaskPending = false
            accountHandler.post {
                if (!probeExecutor.isShutdown && activity.sessionSelection.isDraining()) lockWalletForLifecycle()
            }
        }
        return true
    }

    /** One scheduled executor drives exact Rust steps. Deadline and completion
     * are Rust facts; no guard or native authority flag survives between polls. */
    private fun driveSessionLock(
        lease: SessionSelection.Lease,
        completion: (SessionTransitionResult) -> Unit,
    ) {
        sessionLockReply?.takeIf { it.first == lease.id }?.let { completion(it.second); return }
        sessionLockWaiters[lease.id]?.let { it.add(completion); return }
        sessionLockWaiters[lease.id] = mutableListOf(completion)
        fun terminal(result: SessionTransitionResult) {
            if (result.status !in setOf(0, 5, 15)) activity.sessionSelection.failed(lease)
            activity.runOnUiThread {
                sessionLockReply = lease.id to result
                val callbacks = sessionLockWaiters.remove(lease.id).orEmpty()
                callbacks.forEach { runCatching { it(result) } }
            }
        }
        try {
            probeExecutor.execute {
                try {
                    var next = activity.sessionSelection.step(lease, ::terminal)
                    while (next.status == 4) {
                        activity.sessionSelection.pause(10)
                        next = activity.sessionSelection.step(lease, ::terminal)
                    }
                } catch (_: Exception) {
                    terminal(SessionTransitionResult.unavailable())
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            terminal(SessionTransitionResult.unavailable())
        }
    }

    fun lockWalletForLifecycle() {
        requestKeepAwake.revokeAll()
        qrPresentation.revokeAll()
        // Native completion may precede its main-thread terminal callback.
        // Join that still-owned task instead of claiming a second Lock in the gap.
        if (activity.sessionSelection.requiresExplicitLockRetry()) return
        sessionLockTask?.let { task ->
            // A completed Rust receipt can still be joining native cleanup.
            // Preserve a distinct new fence until that exact task settles.
            if (sessionLockReply?.let { it.first == task.id && it.second.status == 0 } == true &&
                activity.sessionSelection.isDraining()) lifecycleFenceAfterTaskPending = true
            return
        }
        val lease = try { activity.sessionSelection.begin() } catch (_: Exception) {
            activity.runOnUiThread(::showWalletLockFailureGuidance); return
        } ?: return
        sessionLockTask = lease
        lifecycleLockForegroundRetryPending = false
        activity.runOnUiThread { privateWorkEffects.applyRetirements(); publishSessionRetirement() }
        driveSessionLock(lease) { result ->
            activity.runOnUiThread {
                if (!settleSessionLockTask(lease)) return@runOnUiThread
                if (result.status == 0) {
                    if (activity.sessionSelection.current(lease)) appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                } else if (result.status != 15) {
                    showWalletLockFailureGuidance()
                }
                if (result.status == 5 && lifecycleLockForegroundRetryPending && isForeground) {
                    lockWalletForLifecycle()
                }
            }
        }
    }

    fun registeredLockResources(): Boolean {
        val gate = AndroidVaultStorageGate.process
        val root = gate.currentOwner
        if (gate.removalPending || gate.hasObservations || cameraPermission.isPending) return false
        if (root != null && !privateWorkEffects.ownsRoot(root)) return false
        if (activity.cameraAdmissions.hasOwner && root == null) return false
        val needsRoot = activity.frozenPreview.hasOwner || activity.nativeVault.isBusy || walletFlow != null ||
            biometricConfiguration != null || recoveryStarting || setupBeginPending || setupFlow != null ||
            recoveryOwner != null || phraseStarting || wordDisplay?.isTerminal == false ||
            extraWordInput?.hasWork == true || accountRevealId != null || accountDisplayId != null ||
            activity.sharedSpends.hasOwner || activity.addressScans.hasOwner || activity.scanSession.addressPrivacyPending ||
            activity.unifiedScans.hasOwner || activity.scanSession.unifiedPrivacyPending
        if (needsRoot && root == null) return false
        return credentialOperations?.hasPrivateWork != true || privateWorkEffects.hasWork
    }

    /** Explicit Lock joins Rust's executor and each exact native cleanup receipt. */
    fun lockWalletExplicitly(result: MethodChannel.Result, publicFramePainted: Boolean = false) {
        // A completed Rust receipt can outlive its native cleanup. Newly admitted
        // work needs a new Rust fence rather than joining that earlier receipt.
        val lease = try { activity.sessionSelection.beginExplicit(sessionLockTask?.takeUnless { privateWorkEffects.hasLiveWork }) } catch (_: Exception) {
            privateWorkEffects.applyRetirements()
            result.error("vault_storage", "Wallet lock did not complete.", null); return
        }
        if (lease == null) {
            result.error("vault_busy", "Wallet lock is unavailable now.", null); return
        }
        lifecycleLockForegroundRetryPending = false
        sessionLockTask = lease
        val skipPlate = publicFramePainted && isForeground && !appPrivacyCover.held && !privateWorkEffects.hasWork
        if (!skipPlate) appPrivacyCover.selectionTransition(selectionRetired = true)
        var cleanup: Boolean? = null
        var receipt: SessionTransitionResult? = null
        var replied = false
        var deadline: Runnable? = null
        var expireJoin: (() -> Unit)? = null
        fun finish() {
            val closed = receipt ?: return
            if (replied || closed.status == 0 && cleanup == null) return
            if (closed.status == 5 && cleanup == null) {
                // Either deadline settles the same exact native cleanup facts.
                // Clear before invoking: the cleanup callback may finish synchronously.
                val expire = expireJoin; expireJoin = null
                expire?.invoke()
                if (replied) return
            }
            replied = true
            deadline?.let(accountHandler::removeCallbacks)
            val replaced = sessionLockTask != null && sessionLockTask?.id != lease.id
            settleSessionLockTask(lease)
            if (replaced || closed.status == 15 ||
                closed.status == 0 && !activity.sessionSelection.current(lease)) {
                result.error("vault_inactive", "Wallet lock was interrupted.", null); return
            }
            if (closed.status == 0 && cleanup == true && !custodyFault) {
                if (skipPlate && isForeground && !appPrivacyCover.held) appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED)
                else appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                result.success(mapOf("version" to 1, "status" to "locked"))
            } else {
                showWalletLockFailureGuidance()
                val expiredCleanly = closed.status == 5 && cleanup == true && !custodyFault
                result.error(if (expiredCleanly) "vault_busy" else "vault_storage", "Wallet lock did not complete.", null)
            }
        }
        expireJoin = privateWorkEffects.applyRetirementsAndJoin { clean -> cleanup = clean; finish() }
        deadline = Runnable {
            if (!replied) {
                val expire = expireJoin; expireJoin = null
                expire?.invoke()
                if (!replied) {
                    replied = true
                    settleSessionLockTask(lease)
                    activity.sessionSelection.failed(lease)
                    showWalletLockFailureGuidance()
                    result.error(if (cleanup == true && !custodyFault) "vault_busy" else "vault_storage", "Wallet lock did not complete.", null)
                }
            }
        }
        if (!replied) accountHandler.postDelayed(checkNotNull(deadline), 120_000)
        driveSessionLock(lease) { closed -> receipt = closed; finish() }
    }

    fun runtimeNetworkState(): Map<String, Any> {
        val bytes = NativeBridge.networkState()
        require(bytes.size == 16)
        val packet = java.nio.ByteBuffer.wrap(bytes)
        require(packet.int == 0)
        val network = packet.int
        val epoch = packet.long
        require(network in setOf(1, 2) && epoch > 0)
        return mapOf("version" to 1, "network" to network, "epoch" to epoch)
    }

    fun switchNetwork(target: VaultNetwork, expectedSession: ByteArray, result: MethodChannel.Result) {
        val credentialAdmission = result as? CredentialOperationAdmission
        if (credentialAdmission == null) {
            expectedSession.fill(0)
            result.error("vault_unavailable", "Network authorization is unavailable.", null)
            return
        }
        if (!isForeground || custodyBusy || nativeScope != null || activity.cameraAdmissions.hasOwner) {
            expectedSession.fill(0)
            result.error(if (isForeground) "vault_busy" else "vault_inactive", "Finish the current step before switching networks.", null)
            return
        }
        val scope = try { reserveScope(ScopeKind.NETWORK, credentialAdmission.operation) }
            catch (_: Exception) { expectedSession.fill(0); result.error("vault_busy", "Finish the current step before switching networks.", null); return }
        val epoch = runtimeNetworkState()["epoch"] as Long
        val deadline = android.os.SystemClock.elapsedRealtime() + 120_000
        var token: ByteArray? = null
        var generation: ByteArray? = null
        var cancelled = false
        fun sessionCurrent(): Boolean = runCatching {
            val current = WalletPresentation.selectionSessionBytes()
            try { current.contentEquals(expectedSession) } finally { current.fill(0) }
        }.getOrDefault(false)
        fun current() = !cancelled && nativeScope === scope && scope.owner.isCurrent && isForeground &&
            android.os.SystemClock.elapsedRealtime() < deadline && runtimeNetworkState()["epoch"] == epoch
        fun finish(failure: Throwable?) {
            var terminal = failure
            if (terminal == null) try {
                if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
                val observed = activity.inspectOwnedNativeInventory(scope.owner)
                val expected = generation ?: throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                if (observed.state != VaultInventoryState.LOCKED) {
                    throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                }
                val binding = WalletPresentation.binding(checkNotNull(token))
                try {
                    if (!binding.contentEquals(expected)) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                } finally {
                    binding.fill(0)
                }
                val status = activity.rustAdmission.transition { NativeBridge.networkSwitchCommit(checkNotNull(token)) }
                if (status != 0) throw VaultFailure(if (status == 4) VaultFailureCode.BUSY else VaultFailureCode.NATIVE)
                token?.fill(0); token = null
            } catch (error: Exception) { terminal = error }
            var released = true
            token?.let { owned ->
                released = activity.rustAdmission.transition { NativeBridge.networkSwitchCancel(owned) } in setOf(0, 2, 6)
                owned.fill(0); token = null
            }
            generation?.fill(0)
            expectedSession.fill(0)
            if (!released) terminal = VaultFailure(VaultFailureCode.STORAGE)
            val error = terminal
            if (error != null) {
                val code = AndroidVaultStore.failureCode(error as? Exception ?: Exception())
                if (code in setOf(VaultFailureCode.CUSTODY_CORRUPT, VaultFailureCode.CUSTODY_MISSING,
                        VaultFailureCode.STORAGE, VaultFailureCode.NETWORK_MISMATCH)) {
                    if (NativeBridge.viewingInvalidate() != 0) { scope.owner.block(); released = false }
                }
            }
            finishScope(scope, released) {
                if (error == null) result.success(runtimeNetworkState())
                else result.error("vault_${AndroidVaultStore.failureCode(error as? Exception ?: Exception()).name.lowercase(java.util.Locale.ROOT)}",
                    "The network could not be changed.", null)
            }
        }
        scope.credential = try { credentialAdmission.admit(::current, {
            cancelled = true
            // The coordinator reports completion only after its exact credential
            // worker and pending ACK drain. Pre-admission work observes current().
            activity.nativeVault.cancel { cleanup ->
                if (cleanup.isFailure) finish(VaultFailure(VaultFailureCode.STORAGE))
            }
        }) } catch (failure: Exception) {
            finish(failure); return
        }
        probeExecutor.execute {
            val staged = runCatching {
                if (!scope.owner.isCurrent) throw VaultFailure(VaultFailureCode.CANCELLED)
                if (!sessionCurrent()) throw VaultFailure(VaultFailureCode.CANCELLED)
                val observed = activity.inspectOwnedNativeInventory(scope.owner)
                if (observed.state != VaultInventoryState.LOCKED || NativeBridge.viewingStatus() != 0) {
                    throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                }
                val identity = WalletPresentation.binding()
                try {
                    if (NativeBridge.networkBindCurrent(identity) != 0) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                    identity
                } catch (failure: Exception) {
                    identity.fill(0)
                    throw failure
                }
            }
            activity.runOnUiThread {
                if (staged.isFailure) { finish(staged.exceptionOrNull()); return@runOnUiThread }
                generation = staged.getOrNull()
                if (!current()) { finish(VaultFailure(VaultFailureCode.CANCELLED)); return@runOnUiThread }
                fun beginSwitch() {
                    if (!current()) { finish(VaultFailure(VaultFailureCode.CANCELLED)); return }
                    val packet = NativeBridge.networkSwitchBegin(target.wire.toInt(), checkNotNull(generation),
                        if (target == VaultNetwork.TESTNET) checkNotNull(token) else ByteArray(0))
                    val needsRead = try {
                        val status = if (packet.size >= 4) java.nio.ByteBuffer.wrap(packet).int else -1
                        if (packet.size != 40 || status != 0) {
                            finish(VaultFailure(if (status == 4) VaultFailureCode.BUSY else VaultFailureCode.NATIVE))
                            return
                        }
                        token?.fill(0)
                        token = packet.copyOfRange(4, 36)
                        java.nio.ByteBuffer.wrap(packet, 36, 4).int
                    } finally {
                        packet.fill(0)
                    }
                    if (needsRead == 0) finish(null)
                    else if (needsRead == 1) activity.nativeVault.prepareNetworkEntry(checkNotNull(token)) {
                        finish(it.exceptionOrNull())
                    } else finish(VaultFailure(VaultFailureCode.NATIVE))
                }
                if (target != VaultNetwork.TESTNET) {
                    beginSwitch()
                    return@runOnUiThread
                }
                val authorization = NativeBridge.networkAuthorizationBegin(checkNotNull(generation))
                try {
                    if (authorization.size != 36 || java.nio.ByteBuffer.wrap(authorization).int != 0) {
                        finish(VaultFailure(VaultFailureCode.NATIVE)); return@runOnUiThread
                    }
                    token = authorization.copyOfRange(4, 36)
                } finally { authorization.fill(0) }
                activity.nativeVault.authorizeNetworkSwitch(checkNotNull(token), deadline) { outcome ->
                    if (outcome.isFailure) finish(outcome.exceptionOrNull())
                    else beginSwitch()
                }
            }
        }
    }

    fun presentWalletAction(kind: Int, id: String = randomPrivateId(),
        admission: CredentialOperationAdmission? = null, completion: (Result<Unit>) -> Unit) {
        if (!isForeground || custodyFault || admission == null) {
            completion(Result.failure(VaultFailure(if (custodyFault) VaultFailureCode.STORAGE else VaultFailureCode.INACTIVE)))
            return
        }
        val previous = walletFlow
        val engine = credentialFlutterEngine
        val retained = nativeScope?.takeIf { it.kind == ScopeKind.WALLET && it.id == id }
        fun finish(flow: AndroidWalletFlow, scope: NativeScope, outcome: Result<Unit>) {
            if (walletFlow === flow) {
                walletFlow = null; walletFlowId = null; walletFlowKind = null
                if (kind == 3) retiredPasscodeChangeId = id
            }
            finishScope(scope, verifiedCustodyCleanup(outcome, activity.nativeVault.hasCleanupFault)) { completion(outcome) }
        }
        if (previous != null) {
            if (kind != 3 || walletFlowKind != 3 || walletFlowId != id || retained == null) {
                completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
            }
            try {
                val child = admission.admit(
                    { nativeScope === retained && retained.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine },
                    { if (walletFlow === previous) previous.close() })
                retained.credential = child
                previous.resume(child) { finish(previous, retained, it) }
            } catch (error: Exception) { completion(Result.failure(error)) }
            return
        }
        if (custodyBusy || kind == 3 && retiredPasscodeChangeId == id) {
            completion(Result.failure(VaultFailure(if (custodyBusy) VaultFailureCode.BUSY else VaultFailureCode.EXPIRED)))
            return
        }
        val scope = try { reserveScope(ScopeKind.WALLET, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        lateinit var flow: AndroidWalletFlow
        val child = try { admission.admit(
            { nativeScope === scope && scope.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine },
            { if (walletFlowId == id && walletFlowKind == kind) walletFlow?.close() })
        } catch (error: Exception) { finishScope(scope, true) { completion(Result.failure(error)) }; return }
        scope.credential = child
        flow = AndroidWalletFlow(activity, activity.nativeVault, probeExecutor, kind, id, child,
            ownerCurrent = { nativeScope === scope && scope.owner.isCurrent && !activity.isDestroyed && credentialFlutterEngine === engine }) {
            finish(flow, scope, it)
        }
        walletFlow = flow; walletFlowId = id; walletFlowKind = kind
        scope.committed = true
        flow.present()
    }
    fun revealAccount(
        id: String,
        result: MethodChannel.Result,
        export: ((Result<ByteArray?>) -> Unit) -> Unit,
    ) {
        val scope = try { reserveScope(ScopeKind.ACCOUNT, id) }
            catch (error: Exception) {
                result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Account reveal is unavailable now.", null)
                return
            }
        val admission = result as? CredentialOperationAdmission
        val engine = credentialFlutterEngine
        if (admission == null || engine == null) {
            finishScope(scope, true) { result.error("vault_unavailable", null, null) }
            return
        }
        scope.credential = try { admission.admit(
            { nativeScope === scope && scope.owner.isCurrent && credentialFlutterEngine === engine },
            {
                if (nativeScope === scope) {
                    accountObservation?.close()
                    accountRevealId = null
                    activity.nativeVault.cancel { cleanup ->
                        finishScope(scope, cleanup.isSuccess) {
                            result.error(if (cleanup.isSuccess) "vault_cancelled" else "vault_storage", null, null)
                        }
                    }
                }
            })
        } catch (failure: Exception) {
            finishScope(scope, true) { result.error(androidVaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null) }
            return
        }
        accountObservation?.close()
        val observation = AccountRevealObservationOwner(id, engine, {
            nativeScope === scope && scope.owner.isCurrent && scope.owner.privateWork?.live == true &&
                accountDisplayId == id && !custodyFault
        })
        accountObservation = observation
        scope.committed = true
        accountRevealId = id
        fun failed(code: VaultFailureCode) {
            observation.close()
            if (accountRevealId == id) accountRevealId = null
            finishScope(scope, code != VaultFailureCode.STORAGE && !activity.nativeVault.hasCleanupFault) {
                result.error(androidVaultChannelCode(code), "Account reveal did not complete.", null)
            }
        }
        val admitted = runCatching { activity.rustAdmission.transition {
            activity.cameraAdmissions.invalidate()?.invoke()
            nativeScope === scope && scope.owner.isCurrent
        } }.getOrElse {
            recoveryFault = true
            failed(VaultFailureCode.STORAGE)
            return
        }
        if (!admitted) {
            failed(VaultFailureCode.CANCELLED)
            return
        }
        export { completion ->
            val failure = completion.exceptionOrNull()
            if (failure != null) { failed((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE); return@export }
            if (accountRevealId != id) { failed(VaultFailureCode.CANCELLED); return@export }
            val accepted = completion.getOrThrow()
            val display = runCatching {
                if (scope.owner.privateWork?.phase(PrivateWorkPhase.PRIVATE) != true)
                    throw VaultFailure(VaultFailureCode.CANCELLED)
                if (!isForeground) throw VaultFailure(VaultFailureCode.CANCELLED)
                accepted ?: throw VaultFailure(VaultFailureCode.NATIVE)
            }
            if (display.isFailure) {
                activity.nativeVault.cancel { cleanup -> failed(if (cleanup.isFailure) VaultFailureCode.STORAGE else (display.exceptionOrNull() as? VaultFailure)?.code ?: VaultFailureCode.NATIVE) }
                return@export
            }
            publishAccountDisplayAfterRetirement(
                nativeDisplay = display.getOrThrow(),
                id = id,
                discardResponse = activity.nativeVault::discardResponse,
                deliveryFailure = {
                    when {
                        accountRevealId != id || !isForeground -> VaultFailureCode.CANCELLED
                        else -> null
                    }
                },
                result = object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        observation.completed(value as? Map<*, *> ?: throw VaultFailure(VaultFailureCode.NATIVE))
                        result.success(null)
                    }
                    override fun error(code: String, message: String?, details: Any?) = result.error(code, message, details)
                    override fun notImplemented() = result.notImplemented()
                },
                beforePublish = {
                    accountRevealId = null
                    accountDisplayId = id
                },
                channelFailure = {
                    scope.owner.block()
                    coverAccountDisplay()
                },
                failed = ::failed,
            )
        }
    }

    fun coverAccountDisplay() {
        accountObservation?.close()
        coverReviewDisplay()
    }

    fun configureVaultBiometrics(
        result: MethodChannel.Result,
        signingPolicy: WalletSigningPolicy? = null,
    ) {
        if (custodyFault) {
            result.error("vault_storage", "Biometric configuration cleanup was not confirmed.", null)
            return
        }
        if (!isForeground || custodyBusy) {
            result.error("vault_busy", "Biometric configuration is unavailable now.", null)
            return
        }
        val prepared = walletSettings.prepare(result, signingPolicy, activity::vaultBiometricsConfigured) ?: return
        val binding = prepared.binding
        val scope = try { reserveScope(ScopeKind.WALLET, randomPrivateId()) }
        catch (_: Exception) {
            binding.close()
            result.error("vault_busy", "Biometric configuration is unavailable now.", null)
            return
        }
        val owner = BiometricConfigurationOwner<NativeScope>(result, binding, prepared.configured, signingPolicy).apply {
            this.scope = scope
        }
        biometricConfiguration = owner
        val admission = result as? CredentialOperationAdmission
        if (admission == null) {
            biometricConfiguration = null
            binding.close()
            finishScope(scope, true) { result.error("vault_unavailable", null, null) }
            return
        }
        owner.operation = try { admission.admit(
            { biometricConfiguration === owner && nativeScope === scope && scope.owner.isCurrent },
            { if (biometricConfiguration === owner) cancelBiometricConfigurationForLifecycle() })
        } catch (failure: Exception) {
            biometricConfiguration = null
            binding.close()
            finishScope(scope, true) { result.error(androidVaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null) }
            return
        }
        scope.credential = owner.operation
        scope.committed = true
        biometricFlow.start(owner)
    }

    fun writeSlotPresentation(
        name: String,
        avatar: Int,
        expectedSession: ByteArray,
        result: MethodChannel.Result,
        completed: (Throwable?) -> Unit,
    ) {
        val scope = try { reserveScope(ScopeKind.WALLET, randomPrivateId()) }
        catch (_: Exception) {
            expectedSession.fill(0)
            result.error("vault_busy", "Account name is unavailable now.", null)
            return
        }
        val bytes = name.toByteArray(Charsets.UTF_8)
        scope.committed = true
        try {
            activity.nativeVault.writeWalletPresentation(bytes, avatar, expectedSession) { outcome ->
                outcome.getOrNull()?.fill(0)
                finishScope(scope, verifiedCustodyCleanup(outcome, activity.nativeVault.hasCleanupFault)) {
                    completed(outcome.exceptionOrNull())
                }
            }
        } finally {
            bytes.fill(0)
            expectedSession.fill(0)
        }
    }

    fun inspectVaultWithViewing(result: MethodChannel.Result) {
        if (custodyFault) {
            appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
            result.error("vault_storage", "Custody cleanup was not confirmed.", null)
            return
        }
        if (!isForeground || custodyBusy) {
            result.error("vault_busy", "Vault inspection is unavailable now.", null)
            return
        }
        val requestEpoch = ++vaultInspectEpoch
        val ticket = activity.rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        probeExecutor.execute {
            val inventory = activity.inspectNativeInventory()
            val readiness = if (inventory.state == VaultInventoryState.LOCKED) {
                inspectVaultNativeEntry()
            } else null
            activity.runOnUiThread {
                if (!isForeground || requestEpoch != vaultInspectEpoch || custodyBusy ||
                    !activity.rustAdmission.isCurrent(ticket) || storageTicket == null ||
                    !AndroidVaultStorageGate.process.isObservationCurrent(storageTicket)) {
                    result.error("vault_inactive", "Vault inspection was interrupted.", null)
                    return@runOnUiThread
                }
                if (inventory.state != VaultInventoryState.LOCKED) {
                    launchInventoryObserved = true
                    appPrivacyCover.observeInventory(if (inventory.state == VaultInventoryState.EMPTY)
                        PrivacyInventory.EMPTY else PrivacyInventory.UNAVAILABLE)
                    result.success(VaultInspectContract.observed(inventory))
                    return@runOnUiThread
                }
                val nativeEntry = checkNotNull(readiness)
                launchInventoryObserved = true
                when (nativeEntry.first) {
                    VaultInspectContract.NativeEntry.OPENED -> {
                        appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED)
                        result.success(VaultInspectContract.opened(inventory))
                        return@runOnUiThread
                    }
                    VaultInspectContract.NativeEntry.UNAVAILABLE -> {
                        appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
                        result.error(androidVaultChannelCode(checkNotNull(nativeEntry.second)),
                            "Vault inspection did not complete.", null)
                        return@runOnUiThread
                    }
                    VaultInspectContract.NativeEntry.LOCK_THEN_UNLOCK -> {
                        lockVaultInspectSelection(requestEpoch, result) {
                            presentVaultInspectUnlock(requestEpoch, result)
                        }
                        return@runOnUiThread
                    }
                    VaultInspectContract.NativeEntry.UNLOCK -> Unit
                }
                appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                presentVaultInspectUnlock(requestEpoch, result)
            }
        }
    }

    private fun inspectVaultNativeEntry(): Pair<VaultInspectContract.NativeEntry, VaultFailureCode?> {
        val viewingFailure = activity.nativeVault.viewingInventoryFailure()
        val selectedWalletReady = runCatching {
            WalletPresentation.binding().also { it.fill(0) }
        }.isSuccess
        return VaultInspectContract.nativeEntry(
            viewingFailure,
            selectedWalletReady,
            activity.sessionSelection.isDraining(),
        ) to viewingFailure
    }

    private fun lockVaultInspectSelection(
        requestEpoch: Long,
        result: MethodChannel.Result,
        completion: () -> Unit,
    ) {
        probeExecutor.execute {
            val locked = releaseWalletFlowNative(ByteArray(0), lockSelectedWallet = true)
            activity.runOnUiThread {
                if (!isForeground || requestEpoch != vaultInspectEpoch || custodyBusy) {
                    result.error("vault_inactive", "Vault inspection was interrupted.", null)
                } else if (locked.isFailure) {
                    result.error("vault_storage", "Vault inspection did not complete.", null)
                } else completion()
            }
        }
    }

    private fun presentVaultInspectUnlock(requestEpoch: Long, result: MethodChannel.Result) {
        presentVaultInspectUnlockNow(requestEpoch, result)
    }

    private fun presentVaultInspectUnlockNow(requestEpoch: Long, result: MethodChannel.Result) {
        appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
        presentWalletAction(1, admission = result as? CredentialOperationAdmission) { outcome ->
            if (requestEpoch != vaultInspectEpoch) {
                result.error("vault_inactive", "Vault inspection was interrupted.", null)
                return@presentWalletAction
            }
            val failure = outcome.exceptionOrNull() as? VaultFailure
            if (outcome.isFailure) {
                if (failure?.code == VaultFailureCode.CANCELLED && isForeground) {
                    result.success(VaultInspectContract.cancelled())
                } else result.error(androidVaultChannelCode(failure?.code ?: VaultFailureCode.NATIVE),
                    "Vault inspection did not complete.", failure?.diagnostic?.wire())
            } else {
                val refreshedTicket = activity.rustAdmission.ticket()
                val refreshedStorageTicket = AndroidVaultStorageGate.process.observationTicket()
                probeExecutor.execute {
                    val refreshed = activity.inspectNativeInventory()
                    val refreshedEntry = if (refreshed.state == VaultInventoryState.LOCKED) {
                        inspectVaultNativeEntry().first
                    } else null
                    activity.runOnUiThread {
                        if (requestEpoch != vaultInspectEpoch || custodyBusy ||
                            !activity.rustAdmission.isCurrent(refreshedTicket) || refreshedStorageTicket == null ||
                            !AndroidVaultStorageGate.process.isObservationCurrent(refreshedStorageTicket)) {
                            result.error("vault_inactive", "Vault inspection was interrupted.", null)
                        } else if (refreshed.state != VaultInventoryState.LOCKED ||
                            refreshedEntry != VaultInspectContract.NativeEntry.OPENED) {
                            result.error("vault_unavailable", "Vault inspection did not complete.", null)
                        } else {
                            appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                            result.success(VaultInspectContract.opened(refreshed))
                        }
                    }
                }
            }
        }
    }
}
