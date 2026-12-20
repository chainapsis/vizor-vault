package com.keplr.vizor.vault
import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicLong
/**
 * Coordinates shared scopes, session delivery, network changes and lock settlement.
 * Rust owns session transitions. The Activity keeps its live scopes and presenters.
 */
internal sealed class AndroidWalletSession(protected val activity: MainActivity) : AndroidLifecycleDriver.Host {
    protected abstract var nativeScope: NativeScope?
    protected abstract var pendingSetupInterruption: RecoverySetupInterruption?
    protected abstract val setupScope: NativeScope?
    protected abstract val accountChannel: MethodChannel?
    protected abstract val probeExecutor: java.util.concurrent.ExecutorService
    protected abstract val requestKeepAwake: AndroidRequestKeepAwakeController
    protected abstract val qrPresentation: QrPresentationController
    protected abstract val privateWorkEffects: PrivateWorkEffects
    protected abstract var walletFlow: NativeWalletAction?
    protected abstract val wordDisplay: WordDisplayOwner?
    protected abstract val extraWordInput: ExtraWordRelay?
    protected abstract val additionFlow: AdditionRelay?
    protected abstract val phraseStarting: Boolean
    protected abstract val recoveryStarting: Boolean
    protected abstract var accountRevealId: String?
    protected abstract var accountObservation: NativeRevealRelay?
    protected abstract var activeSwitch: NativeSwitchRelay?
    protected abstract var accountDisplayId: String?
    protected abstract val accountHandler: android.os.Handler
    protected abstract val custodyFault: Boolean
    protected abstract val isForeground: Boolean
    protected abstract val setupFlow: SetupFlowRelay?
    protected abstract val setupBeginPending: Boolean
    protected abstract val credentialOperations: CredentialOperationRegistry?
    protected abstract val credentialOperationChannel: CredentialOperationChannel?
    protected abstract val launchDrawHold: LaunchDrawHold?
    protected abstract val appPrivacyCover: AppPrivacyCover
    protected abstract fun coverReviewDisplay(): Unit
    private var sessionDeliveryFailed = false
    fun reserveScope(kind: ScopeKind, id: String, purpose: Admit = Admit.START,
        preserveSetupInterruption: Boolean = false,
        existingWork: PrivateWorkRegistration? = null): NativeScope {
        // Resetting an idle session also runs while the Activity leaves the foreground.
        activity.admissionRefusal(purpose, if (kind == ScopeKind.GENERIC) AdmissionFact.FOREGROUND else 0)
            ?.let { throw VaultFailure(it) }
        if (nativeScope != null) throw VaultFailure(VaultFailureCode.BUSY)
        if (!preserveSetupInterruption) pendingSetupInterruption = null
        val generation = rootGenerationCounter.updateAndGet {
            if (it == Long.MAX_VALUE) throw VaultFailure(VaultFailureCode.STORAGE) else it + 1
        }
        return NativeScope(kind, id, AndroidVaultStorageGate.process.reserveOwner(), generation).also {
            nativeScope = it
            val workKind = when (kind) {
                ScopeKind.SHARED_SPEND -> PrivateWorkCode.SIGNING_ROUND
                ScopeKind.UNIFIED -> PrivateWorkCode.UNIFIED_SCAN
                ScopeKind.ACCOUNT, ScopeKind.PHRASE -> PrivateWorkCode.CREDENTIAL
                // Empty-store bootstrap Lock must finish before the new setup registration.
                ScopeKind.RECOVERY -> null
                ScopeKind.ADDRESS -> PrivateWorkCode.ADDRESS_SCAN
                ScopeKind.WALLET, ScopeKind.NETWORK, ScopeKind.PASSPHRASE -> PrivateWorkCode.CREDENTIAL
                else -> null
            }
            val bound = if (existingWork != null) {
                privateWorkEffects.adopt(existingWork, it.owner,
                    dispatch = { task -> activity.runOnUiThread { task() } },
                    protect = { appPrivacyCover.protectForOsTransition() })
            } else workKind == null || bindScopeWork(it, workKind) != null
            if (!bound) {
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
                retire = { reason -> if (nativeScope === scope) {
                    val revocation = credentialRevocation(reason)
                    when (scope.kind) {
                    ScopeKind.RECOVERY -> {
                        scope.credential?.retire(revocation)
                        activity.setupSession.onScopeRetired(scope, reason)
                    }
                    ScopeKind.ACCOUNT, ScopeKind.NETWORK -> retireProtectedOwners(revocation)
                    ScopeKind.PHRASE -> {
                        scope.credential?.retire(revocation)
                        wordDisplay?.interrupt()
                    }
                    ScopeKind.WALLET, ScopeKind.PASSPHRASE -> {
                        scope.credential?.retire(revocation)
                        if (scope.kind == ScopeKind.WALLET) {
                            walletFlow?.close()
                            if (credentialOperations?.hasPrivateWork == true) credentialOperations?.retire("lock")
                            activity.setupSession.onScopeRetired(scope, reason)
                        } else if (scope.kind == ScopeKind.PASSPHRASE) activity.setupSession.onScopeRetired(scope, reason)
                    }
                    else -> activity.scanSession.interruptScanOwners()
                } } })
    fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit = {}) {
        if (nativeScope !== scope) { runCatching(delivery); return }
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
        runCatching { activity.lifecycleDriver.lockImmediately(screenLost = true) }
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
    /** What a user Lock may join. It needs the OS foreground, not an admission. */
    override fun lifecycleFacts(): Int {
        val gate = AndroidVaultStorageGate.process
        fun bit(fact: Int, set: Boolean) = if (set) fact else 0
        return activity.osLifecycleFacts() or bit(AdmissionFact.FOREGROUND, activity.userCanLock()) or
            bit(AdmissionFact.ROOT_REGISTERED, gate.currentOwner?.let(privateWorkEffects::ownsRoot) == true) or
            bit(AdmissionFact.EXCLUSIVE, gate.removalPending || gate.hasObservations) or
            bit(AdmissionFact.UNREGISTERED, credentialOperations?.hasPrivateWork == true && !privateWorkEffects.hasWork) or
            bit(AdmissionFact.UNCOVERED, isForeground && !appPrivacyCover.held)
    }
    /** Runs one effect of a lifecycle result. Rust chose it and its order. */
    override fun lifecycleEffect(effect: Int) {
        when (effect) {
            LifecycleEffect.COVER -> appPrivacyCover.selectionTransition(selectionRetired = true)
            LifecycleEffect.RETIRE -> {
                (RustCameraAdapter.activeHost as? QrCameraView)?.pauseTorchForFocus()
                requestKeepAwake.revokeAll()
                qrPresentation.revokeAll()
                privateWorkEffects.applyRetirements()
            }
            LifecycleEffect.END_OWNERS -> {
                walletFlow?.close()
                retireProtectedOwners("lock")
                activity.setupSession.onLifecycleOwnersEnd()
                wordDisplay?.interrupt()
                activity.scanSession.interruptScanOwners()
            }
            LifecycleEffect.STOP -> activity.stopProtectedWork()
            LifecycleEffect.IDLE_RESET -> activity.resetIdleSession()
            LifecycleEffect.PUBLISH -> if (credentialOperationChannel != null) publishSessionState()
            LifecycleEffect.RESUME -> activity.resumeAfterLifecycleLock()
            LifecycleEffect.REFRESH_COVER -> appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
            LifecycleEffect.KEEP_FRAME -> appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED)
            LifecycleEffect.LOCK_FAILED -> showWalletLockFailureGuidance()
            LifecycleEffect.EXPIRE_APPROVAL -> activity.nativeVault.endApproval(VaultFailureCode.EXPIRED)
            LifecycleEffect.CANCEL_APPROVAL -> activity.nativeVault.endApproval(VaultFailureCode.CANCELLED)
            LifecycleEffect.CLEANUP_DELAYED -> activity.sharedSpends.reportDelayedCleanup()
            LifecycleEffect.UNIFIED_COVER, LifecycleEffect.UNIFIED_RETIRE ->
                activity.unifiedScans.effect(effect)
            else -> activity.addressScans.effect(effect)
        }
    }
    override fun lifecycleOwner(owner: Int) {
        when (owner) {
            DirtyOwner.CREDENTIAL -> activity.setupSession.dispatchNativeCredentialChanged()
            // A shared-slot notification belongs to the current specialized owner.
            DirtyOwner.PROTECTED -> {
                accountObservation?.nativeChanged()
                activeSwitch?.nativeChanged()
            }
            DirtyOwner.REVEAL -> accountObservation?.nativeChanged()
            DirtyOwner.SWITCH -> activeSwitch?.nativeChanged()
            DirtyOwner.SETTINGS, DirtyOwner.PRESENTATION -> credentialOperations?.slotChanged(owner)
            DirtyOwner.SETUP, DirtyOwner.EXTRA_WORD, DirtyOwner.ADDITION -> activity.setupSession.dispatchNativeOwnerEffects(owner)
            DirtyOwner.PERMISSION -> activity.scanSession.permissionChanged()
            DirtyOwner.ADDRESS_FLOW -> activity.addressScans.effect(ScanSignal.FLOW_CHANGED)
            DirtyOwner.UNIFIED_FLOW -> activity.unifiedScans.effect(ScanSignal.UNIFIED_CHANGED)
        }
    }
    override fun lifecycleDrainApplied() {
        activity.nativeVault.lifecycleDrainApplied()
    }
    fun lockWallet(result: MethodChannel.Result, publicFramePainted: Boolean) =
        activity.lifecycleDriver.request(LifecycleEvent.USER_LOCK, if (publicFramePainted) 1 else 0) { reply ->
            when (reply) {
                LifecycleReply.LOCKED -> result.success(mapOf("version" to 1, "status" to "locked"))
                LifecycleReply.BUSY -> result.error("vault_busy", "Wallet lock is unavailable now.", null)
                LifecycleReply.INTERRUPTED -> result.error("vault_inactive", "Wallet lock was interrupted.", null)
                else -> result.error("vault_storage", "Wallet lock did not complete.", null)
            }
        }
    fun runtimeNetworkState(): Map<String, Any> {
        val bytes = NativeBridge.networkState()
        require(bytes.size == 16)
        val packet = requireNotNull(NetworkStateResultPacket.decode(bytes))
        require(packet.status == 0)
        val network = packet.network
        val epoch = packet.epoch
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
        val switchWork = privateWorkEffects.begin(PrivateWorkCode.CREDENTIAL) {
            activeSwitch?.cancel(ProtectedReason.BACKGROUND)
        } ?: run { expectedSession.fill(0); result.error("vault_busy", null, null); return }
        val relay = switchWork.let { work ->
            NativeSwitchRelay(
                ticket = work.ticket,
                nowMs = android.os.SystemClock::elapsedRealtime,
                apply = { res -> activity.runOnUiThread { activity.lifecycleDriver.applyResult(res) } },
            )
        }
        activeSwitch = relay
        // Rust reserves the selected identity here. The storage binding is
        // checked on the worker before either authorization or staging.
        relay.admitBound(target.wire.toInt(), activity.admissionFacts(), switchWork.ticket)?.let { failure ->
            relay.close()
            if (activeSwitch === relay) activeSwitch = null
            switchWork.end(failure != VaultFailureCode.STORAGE)
            expectedSession.fill(0)
            result.error(androidVaultChannelCode(failure), null, null)
            return
        }
        switchWork.protectedDeadline = true
        relay.onFailure = { ticket, code -> activity.window.decorView.post { activity.nativeVault.protectedFailed(ticket, code) } }
        fun advance(step: Int) = relay.step(step, SwitchStepStatus.OK).acceptedFor(relay.ticket)
        val scope = try { reserveScope(ScopeKind.NETWORK, credentialAdmission.operation, Admit.OWNED, existingWork = switchWork) }
            catch (error: Exception) {
                relay.close()
                if (activeSwitch === relay) activeSwitch = null
                switchWork.end(true)
                expectedSession.fill(0)
                result.error(androidVaultChannelCode(AndroidVaultStore.failureCode(error)), "Finish the current step before switching networks.", null)
                return
            }
        val epoch = runtimeNetworkState()["epoch"] as Long
        val deadline = protectedActionDeadline(android.os.SystemClock.elapsedRealtime()) ?: Long.MIN_VALUE
        var token: ByteArray? = null
        var generation: ByteArray? = null
        var cancelled = false
        fun sessionCurrent(): Boolean = runCatching {
            val current = WalletPresentation.selectionSessionBytes()
            try { current.contentEquals(expectedSession) } finally { current.fill(0) }
        }.getOrDefault(false)
        fun current() = !cancelled && activeSwitch === relay && nativeScope === scope && scope.owner.isCurrent && isForeground &&
            android.os.SystemClock.elapsedRealtime() < deadline && runtimeNetworkState()["epoch"] == epoch
        var finishing = false
        fun finish(failure: Throwable?) {
            if (finishing) return
            finishing = true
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
                } finally { binding.fill(0) }
                if (!advance(SwitchStep.COMMIT_BEGIN)) throw VaultFailure(VaultFailureCode.CANCELLED)
                val status = activity.rustAdmission.transition { NativeBridge.networkSwitchCommit(checkNotNull(token)) }
                if (status != 0) {
                    relay.step(SwitchStep.COMMITTED, SwitchStepStatus.FAILED)
                    throw VaultFailure(if (status == VaultStatusCode.PENDING) VaultFailureCode.BUSY else VaultFailureCode.NATIVE)
                }
                token?.fill(0); token = null
                val committed = relay.step(SwitchStep.COMMITTED, SwitchStepStatus.OK)
                if (!committed.acceptedFor(relay.ticket) && (committed.status != 0 || committed.ticket != relay.ticket ||
                        committed.reply != ProtectedOutcome.COMPLETED)) throw VaultFailure(VaultFailureCode.STORAGE)
            } catch (error: Exception) { terminal = error }
            var released = try {
                token?.let { owned ->
                    activity.rustAdmission.transition { NativeBridge.networkSwitchCancel(owned) } in networkCancelStatuses
                } ?: true
            } finally {
                token?.fill(0); token = null
                generation?.fill(0)
                expectedSession.fill(0)
            }
            if (!released) terminal = VaultFailure(VaultFailureCode.STORAGE)
            val error = terminal
            if (error != null) relay.cancel(ProtectedReason.USER)
            if (error != null) {
                val code = AndroidVaultStore.failureCode(error as? Exception ?: Exception())
                if (code in setOf(VaultFailureCode.CUSTODY_CORRUPT, VaultFailureCode.CUSTODY_MISSING,
                        VaultFailureCode.STORAGE, VaultFailureCode.NETWORK_MISMATCH)) {
                    if (NativeBridge.viewingInvalidate() != 0) { scope.owner.block(); released = false }
                }
            }
            fun complete(clean: Boolean) {
                if (!clean) {
                    scope.owner.block()
                    released = false
                }
                relay.close()
                if (activeSwitch === relay) activeSwitch = null
                finishScope(scope, released) {
                    if (!released) result.error("vault_storage", null, null)
                    else if (error == null) result.success(runtimeNetworkState())
                    else result.error("vault_${AndroidVaultStore.failureCode(error as? Exception ?: Exception()).name.lowercase(java.util.Locale.ROOT)}",
                        "The network could not be changed.", null)
                }
            }
            activity.lifecycleDriver.request(LifecycleEvent.SETTLE) { reply ->
                if (error == null) relay.settleCommitted(reply, ::complete)
                else complete(reply == LifecycleReply.SETTLED)
            }
        }
        val credential = try { credentialAdmission.admitNative(::current, {
            cancelled = true
            // The coordinator reports completion only after its exact credential
            // worker and pending ACK drain. Pre-admission work observes current().
            activity.nativeVault.cancel { cleanup ->
                if (cleanup.isFailure) finish(VaultFailure(VaultFailureCode.STORAGE))
            }
        }, sharedWork = switchWork) } catch (failure: Exception) {
            finish(failure); return
        }
        scope.credential = credential
        if (credential.ticket != relay.ticket) {
            finish(VaultFailure(VaultFailureCode.CANCELLED))
            return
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
                    relay.bindCurrent(identity)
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
                        val status = if (packet.size >= 4) packet.packetReader().int else -1
                        if (packet.size != 40 || status != 0) {
                            finish(VaultFailure(if (status == VaultStatusCode.PENDING) VaultFailureCode.BUSY else VaultFailureCode.NATIVE))
                            return
                        }
                        token?.fill(0)
                        token = packet.copyOfRange(4, 36)
                        packet.packetReader(36, 4).int
                    } finally {
                        packet.fill(0)
                    }
                    if (needsRead == 0) {
                        finish(if (advance(SwitchStep.STAGED_CACHED)) null else VaultFailure(VaultFailureCode.CANCELLED))
                    } else if (needsRead == 1) {
                        if (!advance(SwitchStep.STAGED_READ)) { finish(VaultFailure(VaultFailureCode.CANCELLED)); return }
                        activity.nativeVault.prepareNetworkEntry(checkNotNull(token)) {
                            if (it.isFailure) {
                                relay.step(SwitchStep.PREPARED, SwitchStepStatus.FAILED)
                                finish(it.exceptionOrNull())
                            } else finish(if (advance(SwitchStep.PREPARED)) null else VaultFailure(VaultFailureCode.CANCELLED))
                        }
                    } else finish(VaultFailure(VaultFailureCode.NATIVE))
                }
                if (target != VaultNetwork.TESTNET) {
                    beginSwitch()
                    return@runOnUiThread
                }
                val authorization = NativeBridge.networkAuthorizationBegin(checkNotNull(generation))
                try {
                    if (authorization.size != 36 || authorization.packetReader().int != 0) {
                        finish(VaultFailure(VaultFailureCode.NATIVE)); return@runOnUiThread
                    }
                    token = authorization.copyOfRange(4, 36)
                } finally { authorization.fill(0) }
                activity.nativeVault.authorizeNetworkSwitch(checkNotNull(token), deadline) { outcome ->
                    if (outcome.isFailure) finish(outcome.exceptionOrNull())
                    else {
                        if (!advance(SwitchStep.AUTHORIZED)) { finish(VaultFailure(VaultFailureCode.CANCELLED)); return@authorizeNetworkSwitch }
                        beginSwitch()
                    }
                }
            }
        }
    }
    protected fun closeAccountObservation() {
        val previous = accountObservation
        accountObservation = null
        previous?.close()
    }

    fun retireProtectedOwners(reason: String) {
        val scope = nativeScope
        val display = accountDisplayId
        val pending = accountRevealId
        accountDisplayId = null
        accountRevealId = null
        closeAccountObservation()
        (display ?: pending)?.let { id ->
            qrPresentation.revoke(id)
            runCatching { accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to "account", "id" to id)) }
        }
        if (scope?.kind == ScopeKind.ACCOUNT) {
            if (pending == scope.id) {
                activity.nativeVault.cancelForLifecycle(reason) { cleanup -> finishScope(scope, cleanup.isSuccess) }
            } else if (display == scope.id) finishScope(scope, true)
        }
        val relay = activeSwitch
        // The switch completion owns listener removal, including after a committed Lock.
        if (scope?.kind == ScopeKind.NETWORK) scope.credential?.retire(reason)
        relay?.cancel(ProtectedReason.BACKGROUND)
    }

    fun coverAccountDisplay() {
        closeAccountObservation()
        coverReviewDisplay()
    }
    private companion object {
        /** Process-wide identity survives Activity replacement and never wraps. */
        val rootGenerationCounter = AtomicLong(0)
    }
}
