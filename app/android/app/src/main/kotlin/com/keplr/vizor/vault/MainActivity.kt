package com.keplr.vizor.vault

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.res.Configuration
import android.content.Intent
import android.content.IntentFilter
import android.content.ComponentName
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.MotionEvent
import android.view.ViewGroup
import android.view.WindowManager
import android.view.accessibility.AccessibilityManager
import androidx.core.content.ContextCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject
import java.security.SecureRandom
import java.lang.ref.WeakReference
import java.nio.ByteBuffer
import java.util.concurrent.Executors

internal fun verifiedCustodyCleanup(outcome: Result<*>, cleanupFault: Boolean): Boolean {
    if (cleanupFault) return false
    if (outcome.isSuccess) return true
    return (outcome.exceptionOrNull() as? VaultFailure)?.code
        ?.let { it != VaultFailureCode.STORAGE } == true
}

internal const val WALLET_AUTHORIZATION_TTL_MS = 120_000L

internal fun walletAuthorizationDeadline(now: Long): Long =
    Math.addExact(now, WALLET_AUTHORIZATION_TTL_MS)

internal fun walletAuthorizationIsFresh(deadline: Long?, now: Long): Boolean =
    deadline != null && now < deadline

internal fun walletBiometricSettlementStatus(requested: String, deadline: Long?, now: Long): String =
    if (requested == "configured" && !walletAuthorizationIsFresh(deadline, now)) "cancelled"
    else requested

internal fun releaseStaleBiometricAuthorization(
    packet: ByteArray?,
    cancel: (ByteArray) -> Boolean,
): Boolean {
    if (packet == null) return true
    var token: ByteArray? = null
    return try {
        if (packet.size != 44) return false
        val source = ByteBuffer.wrap(packet)
        val status = source.int
        source.long
        token = ByteArray(32).also(source::get)
        if (status != 0) true
        else if (token.all { it == 0.toByte() }) false
        else cancel(token)
    } catch (_: Exception) {
        false
    } finally {
        token?.fill(0)
        packet.fill(0)
    }
}

internal class BiometricConfigurationAttemptState {
    private var pending = false
    private var deferredStatus: String? = null

    fun start() { check(!pending); pending = true }
    fun finish(): String? {
        pending = false
        return deferredStatus.also { deferredStatus = null }
    }
    fun settle(status: String): String? {
        if (!pending) return status
        if (deferredStatus == null) deferredStatus = status
        return null
    }
}

internal fun vaultLauncherIntent(component: ComponentName): Intent = Intent(Intent.ACTION_MAIN).apply {
    this.component = component
    addCategory(Intent.CATEGORY_LAUNCHER)
}

internal fun androidVaultChannelCode(code: VaultFailureCode): String = when (code) {
    VaultFailureCode.WALLET_FULL -> "vault_wallet_full"
    VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED -> "one_time_address_verification_disabled"
    VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE -> "one_time_address_verification_setting_unavailable"
    VaultFailureCode.UNSUPPORTED_REQUEST -> "vault_unsupported_request"
    VaultFailureCode.UNSUPPORTED_VERSION -> "vault_unsupported_version"
    else -> "vault_${code.name.lowercase(java.util.Locale.ROOT)}"
}

internal fun publishAccountDisplayAfterRetirement(
    nativeDisplay: ByteArray,
    id: String,
    discardResponse: (((Result<Unit>) -> Unit) -> Unit),
    deliveryFailure: () -> VaultFailureCode?,
    result: MethodChannel.Result,
    beforePublish: () -> Unit,
    channelFailure: () -> Unit,
    failed: (VaultFailureCode) -> Unit,
) {
    // The coordinator owns nativeDisplay and erases it during retirement. Only
    // the final public QR display DTO is copied across the synchronous channel.
    val display = nativeDisplay.copyOf()
    var callbackEntered = false
    try {
        discardResponse { cleanup ->
            callbackEntered = true
            try {
                val failure = if (cleanup.isFailure) VaultFailureCode.STORAGE else deliveryFailure()
                if (failure != null) {
                    failed(failure)
                } else {
                    beforePublish()
                    if (runCatching {
                            result.success(mapOf("version" to 1, "id" to id, "display" to display))
                        }.isFailure) {
                        channelFailure()
                    }
                }
            } finally {
                display.fill(0)
            }
        }
    } catch (failure: Throwable) {
        if (!callbackEntered) display.fill(0)
        throw failure
    }
}

open class MainActivity : FlutterActivity() {
    // The exported launcher has no Intent transport. Keep engine configuration
    // fixed even when another application explicitly addresses this Activity.
    override fun getCachedEngineId(): String? = null
    override fun getCachedEngineGroupId(): String? = null
    override fun getDartEntrypointFunctionName(): String = "main"
    override fun getDartEntrypointLibraryUri(): String? = null
    override fun getDartEntrypointArgs(): List<String>? = null
    override fun getInitialRoute(): String = "/"
    override fun getAppBundlePath(): String = FlutterInjector.instance().flutterLoader().findAppBundlePath()
    override fun getFlutterEngineFlags(): List<String> = emptyList()
    public override fun getBackgroundMode(): BackgroundMode = BackgroundMode.opaque
    override fun shouldHandleDeeplinking(): Boolean = false
    override fun shouldDestroyEngineWithHost(): Boolean = true
    override fun shouldRestoreAndSaveState(): Boolean = true
    private var pendingSetupInterruption: RecoverySetupInterruption? = null

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onRetainNonConfigurationInstance(): Any? = pendingSetupInterruption

    override fun onNewIntent(intent: Intent) {
        pendingSetupInterruption = null
        vaultInspectEpoch += 1
        super.onNewIntent(vaultLauncherIntent(componentName))
    }

    internal fun acknowledgeSetupInterruption(arguments: Any?): Map<String, Any>? {
        val request = arguments as? Map<*, *> ?: return null
        if (request.keys != setOf("version", "code") || request["version"] !is Int || request["version"] != 1 ||
            request["code"] != RecoverySetupInterruption.INTERRUPTED.wireCode) return null
        val pending = pendingSetupInterruption != null
        pendingSetupInterruption = null
        return mapOf("version" to 1, "status" to if (pending) "acknowledged" else "absent")
    }

    internal fun inventoryWithSetupInterruption(inventory: AndroidVaultInventory): Map<String, Any> {
        if (inventory.state != VaultInventoryState.EMPTY) pendingSetupInterruption = null
        val code = pendingSetupInterruption?.wireCode
        return if (code == null) inventory.wire() else inventory.wire() + ("setupInterruption" to code)
    }

    private enum class ScopeKind { WALLET, NETWORK, RECOVERY, PHRASE, PASSPHRASE, ACCOUNT, SHARED_SPEND, ADDRESS, UNIFIED, GENERIC }
    private class NativeScope(var kind: ScopeKind, var id: String, val owner: AndroidVaultStorageGate.Owner,
        val captureRootGeneration: Long) {
        var committed = false
        var pendingFinish: Boolean? = null
        var credential: CredentialOperationOwner? = null
    }
    internal var sessionPresentationDriver: SessionPresentationDriver = RustSessionPresentationDriver
    @Volatile private var nativeScope: NativeScope? = null
    private fun reserveScope(kind: ScopeKind, id: String, preserveSetupInterruption: Boolean = false): NativeScope {
        sessionSelection.requireAdmission()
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
    private fun bindScopeWork(scope: NativeScope, workKind: Int): PrivateWorkRegistration? =
        privateWorkEffects.bind(workKind, scope.owner,
                dispatch = { task -> runOnUiThread { task() } },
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
                            nativeVault.cancel { cleanup -> finishScope(scope, cleanup.isSuccess) }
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
                    else -> interruptScanOwners()
                } })

    private fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit = {}) {
        if (nativeScope !== scope) { runCatching(delivery); return }
        val capture = currentCapture?.takeIf { it.source.rootGeneration == scope.captureRootGeneration }
        if (capture != null && !capture.presentationReleased) {
            val clean = verified && !capture.hasCleanupFault
            scope.pendingFinish = scope.pendingFinish?.let { it && clean } ?: clean
            if (!clean) scope.owner.block()
            runCatching(delivery)
            return
        }
        // No original hidden ACK is evidence that a separate native image disappeared.
        if (!frozenPreview.clear(scope.id) || !frozenPreview.absent(scope.id)) { scope.owner.block(); return }
        // A selected cleanup may race the automatic delivery receipt. Retain
        // the same root until the unified close/drained-hidden barrier joins it.
        if (unifiedScans.owns(scope.id)) {
            val selection = when (scope.kind) {
                ScopeKind.SHARED_SPEND -> "request"
                ScopeKind.ADDRESS -> "address"
                else -> null
            }
            if (selection != null && unifiedScans.selectedClosed(scope.id, selection, verified)) {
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
    private fun finishScope(kind: ScopeKind, id: String, verified: Boolean, delivery: () -> Unit) {
        val scope = nativeScope?.takeIf { it.kind == kind && it.id == id }
        if (scope != null) finishScope(scope, verified, delivery) else delivery()
    }
    private fun sharedSpendError(id: String, code: String) = mapOf(
        "version" to 1, "kind" to "sharedSpend", "id" to id,
        "phase" to "error", "result" to mapOf("code" to code),
    )
    private fun sharedSpendError(id: String, failure: VaultFailure) = mapOf(
        "version" to 1, "kind" to "sharedSpend", "id" to id,
        "phase" to "error", "result" to failure.signingErrorResult(),
    )
    private val probeExecutor = Executors.newSingleThreadExecutor()
    internal var sessionSelection: SessionSelection = AndroidSessionSelection.process
    internal var privacyTransitionDriver: PrivacyTransitionDriver = RustPrivacyTransitionDriver
    private val presentationStore get() = AndroidVaultPresentationStore(VaultNamespace.directory(
        applicationContext.noBackupFilesDir.toPath(), "vault-presentation-v1"))
    private var autoLockOwner: AndroidAutoLockOwner? = null
    private val autoLockSettings by lazy {
        AndroidAutoLockSettings({ AndroidAutoLock.read(presentationStore) },
            { AndroidAutoLock.write(presentationStore, it) }, { isForeground },
            { cancelCredentialForScreenOff(leavingForeground = false) })
    }
    private fun requestAutoLockImmediately() {
        autoLockOwner?.lockImmediately() ?: lockWalletForLifecycle()
    }
    private val oneTimeVerification by lazy {
        experimentalSettings(ExperimentalPreference.ONE_TIME_ADDRESS_VERIFICATION,
            VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE,
            oneTimeVerificationProcessState, NativeBridge::oneTimeAddressVerificationPolicySet)
    }
    private fun experimentalSettings(preference: ExperimentalPreference, unavailableCode: VaultFailureCode,
                                     state: ExperimentalSettings.State, nativeSet: (Int) -> Int): ExperimentalSettings =
        ExperimentalSettings(
            object : ExperimentalPreferenceStore {
                override fun read() = presentationStore.readExperimental(preference)
                override fun begin() = presentationStore.beginExperimentalMutation(preference)
                override fun write(enabled: Boolean) = presentationStore.writeExperimental(preference, enabled)
                override fun commit() = presentationStore.commitExperimentalMutation(preference)
            },
            rustAdmission,
            { isForeground && !custodyFault && !custodyBusy && nativeScope == null &&
                !cameraAdmissions.hasOwner && sharedDisplayId == null },
            unavailableCode,
            state,
            nativeSet,
        )

    private var screenOffReceiverRegistered = false
    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                requestKeepAwake.revokeAll()
                qrPresentation.revokeAll()
                cancelCredentialForScreenOff()
            }
        }
    }
    // This is a native worker resource, not selected-session authority.
    private var sessionLockTask: SessionSelection.Lease? = null
    private var lifecycleFenceAfterTaskPending = false
    // Scheduling only: retain one foreground request behind the current executor.
    private var lifecycleLockForegroundRetryPending = false
    // Exact executor reply fan-out only; Rust still owns admission and success.
    private val sessionLockWaiters = mutableMapOf<Long, MutableList<(SessionTransitionResult) -> Unit>>()
    private var sessionLockReply: Pair<Long, SessionTransitionResult>? = null
    private fun showWalletLockFailureGuidance() {
        launchDrawHold?.close()
        appPrivacyCover.safeReturn()
        if (credentialOperationChannel != null) publishSessionState()
    }

    private var sessionDeliveryFailed = false
    private fun sessionDeliveryDidFail() {
        if (sessionDeliveryFailed) return
        // Terminal transport binding failure, not a second session authority.
        // Latch before effects: cleanup can synchronously publish revocations.
        sessionDeliveryFailed = true
        AndroidVaultStorageGate.process.block()
        runCatching { sessionPresentationDriver.snapshot(true) }
        runCatching { appPrivacyCover.protectForOsTransition() }
        runCatching { credentialOperations?.transportFailed() }
        runCatching { retirePrivateForInactivity(preserveNativeVault = false, stopped = true) }
        runCatching { lockWalletForLifecycle() }
    }
    private fun publishSessionState(): Boolean {
        if (sessionDeliveryFailed) return false
        val snapshot = runCatching { sessionPresentationDriver.snapshot(custodyFault) }.getOrNull()
        val delivered = snapshot != null && credentialOperationChannel?.sessionState(snapshot.fields()) == true
        if (!delivered) sessionDeliveryDidFail()
        return delivered && !sessionDeliveryFailed
    }

    private fun publishSessionRetirement(publicFramePainted: Boolean = false) {
        if (!publicFramePainted || !isForeground || appPrivacyCover.held)
            appPrivacyCover.selectionTransition(selectionRetired = true)
        if (credentialOperationChannel != null) publishSessionState()
    }

    private fun retryWalletLockOnForeground() {
        lifecycleLockForegroundRetryPending = sessionSelection.isDraining() && !sessionSelection.requiresExplicitLockRetry()
        if (lifecycleLockForegroundRetryPending) lockWalletForLifecycle()
    }

    private fun shutdownLifecycleLockOwner() {
        lifecycleLockForegroundRetryPending = false
        lifecycleFenceAfterTaskPending = false
        sessionLockTask?.let(sessionSelection::abandon)
        sessionLockTask = null
        probeExecutor.shutdownNow()
    }

    private fun settleSessionLockTask(lease: SessionSelection.Lease): Boolean {
        if (sessionLockTask?.id != lease.id) return false
        sessionLockTask = null
        if (lifecycleFenceAfterTaskPending) {
            lifecycleFenceAfterTaskPending = false
            accountHandler.post {
                if (!probeExecutor.isShutdown && sessionSelection.isDraining()) lockWalletForLifecycle()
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
            if (result.status !in setOf(0, 5, 15)) sessionSelection.failed(lease)
            runOnUiThread {
                sessionLockReply = lease.id to result
                val callbacks = sessionLockWaiters.remove(lease.id).orEmpty()
                callbacks.forEach { runCatching { it(result) } }
            }
        }
        try {
            probeExecutor.execute {
                try {
                    var next = sessionSelection.step(lease, ::terminal)
                    while (next.status == 4) {
                        sessionSelection.pause(10)
                        next = sessionSelection.step(lease, ::terminal)
                    }
                } catch (_: Exception) {
                    terminal(SessionTransitionResult.unavailable())
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            terminal(SessionTransitionResult.unavailable())
        }
    }

    private fun lockWalletForLifecycle() {
        requestKeepAwake.revokeAll()
        qrPresentation.revokeAll()
        // Native completion may precede its main-thread terminal callback.
        // Join that still-owned task instead of claiming a second Lock in the gap.
        if (sessionSelection.requiresExplicitLockRetry()) return
        sessionLockTask?.let { task ->
            // A completed Rust receipt can still be joining native cleanup.
            // Preserve a distinct new fence until that exact task settles.
            if (sessionLockReply?.let { it.first == task.id && it.second.status == 0 } == true &&
                sessionSelection.isDraining()) lifecycleFenceAfterTaskPending = true
            return
        }
        val lease = try { sessionSelection.begin() } catch (_: Exception) {
            runOnUiThread(::showWalletLockFailureGuidance); return
        } ?: return
        sessionLockTask = lease
        lifecycleLockForegroundRetryPending = false
        runOnUiThread { privateWorkEffects.applyRetirements(); publishSessionRetirement() }
        driveSessionLock(lease) { result ->
            runOnUiThread {
                if (!settleSessionLockTask(lease)) return@runOnUiThread
                if (result.status == 0) {
                    if (sessionSelection.current(lease)) appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                } else if (result.status != 15) {
                    showWalletLockFailureGuidance()
                }
                if (result.status == 5 && lifecycleLockForegroundRetryPending && isForeground) {
                    lockWalletForLifecycle()
                }
            }
        }
    }

    private fun registeredLockResources(): Boolean {
        val gate = AndroidVaultStorageGate.process
        val root = gate.currentOwner
        if (gate.removalPending || gate.hasObservations || cameraPermission.isPending) return false
        if (root != null && !privateWorkEffects.ownsRoot(root)) return false
        if (cameraAdmissions.hasOwner && root == null) return false
        val needsRoot = frozenPreview.hasOwner || nativeVault.isBusy || walletFlow != null ||
            biometricConfiguration != null || recoveryStarting || setupBeginPending || setupFlow != null ||
            recoveryOwner != null || phraseStarting || wordDisplay?.isTerminal == false ||
            extraWordInput?.hasWork == true || accountRevealId != null || accountDisplayId != null ||
            sharedSpends.hasOwner || addressScans.hasOwner || addressPrivacyId != null ||
            unifiedScans.hasOwner || unifiedPrivacyId != null
        if (needsRoot && root == null) return false
        return credentialOperations?.hasPrivateWork != true || privateWorkEffects.hasWork
    }

    /** Explicit Lock joins Rust's executor and each exact native cleanup receipt. */
    private fun lockWalletExplicitly(result: MethodChannel.Result, publicFramePainted: Boolean = false) {
        // A completed Rust receipt can outlive its native cleanup. Newly admitted
        // work needs a new Rust fence rather than joining that earlier receipt.
        val lease = try { sessionSelection.beginExplicit(sessionLockTask?.takeUnless { privateWorkEffects.hasLiveWork }) } catch (_: Exception) {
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
                closed.status == 0 && !sessionSelection.current(lease)) {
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
                    sessionSelection.failed(lease)
                    showWalletLockFailureGuidance()
                    result.error(if (cleanup == true && !custodyFault) "vault_busy" else "vault_storage", "Wallet lock did not complete.", null)
                }
            }
        }
        if (!replied) accountHandler.postDelayed(checkNotNull(deadline), 120_000)
        driveSessionLock(lease) { closed -> receipt = closed; finish() }
    }

    private fun screenIsInteractive(): Boolean =
        AndroidAutoLock.deviceSafe(this)
    private fun cancelCredentialForScreenOff(leavingForeground: Boolean = true) {
        appPrivacyCover.protectForOsTransition()
        requestAutoLockImmediately()
        if (leavingForeground || !screenIsInteractive()) isForeground = false
        cameraPermission.background()
        vaultInspectEpoch += 1
        frozenPreview.clearAll()
        qrPresentation.revokeAll()
        privateWorkEffects.applyRetirements()
        addressScans.applyRetirements()
        val capture = currentCapture
        val scope = nativeScope
        // Retirement posted the exact stop; preserve its closed/never-started
        // admission until that resource receipt and root cleanup actually drain.
        val retainedCapture = scope != null && privateWorkEffects.ownsRoot(scope.owner) &&
            (capture == null || capture.source.rootGeneration == scope.captureRootGeneration)
        if (!retainedCapture) cameraAdmissions.invalidate()?.invoke()
        nativeVault.retireForInactivity()
    }

    private val idlePreferences = AndroidIdlePreferenceController(
        { window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 },
        { enabled ->
            if (enabled) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        },
        SystemVaultScheduler(),
    )
    private val requestKeepAwake by lazy { AndroidRequestKeepAwakeController(idlePreferences) }
    private val qrPresentation by lazy {
        QrPresentationController(AndroidWindowQrPresentationEffects(window, idlePreferences))
    }
    private val cameraAdmissions = CameraAdmissionRegistry()
    private val rustAdmission = AndroidRustAdmission()
    internal var privateWorkFactory: (Int) -> PrivateWork = ::RustPrivateWork
    private val privateWorkEffects = PrivateWorkEffects { privateWorkFactory(it) }
    internal val nativeVault: AndroidVaultCoordinator by lazy { createNativeVault(
        rustAdmission,
        { nativeScope?.owner ?: throw VaultFailure(VaultFailureCode.BUSY) },
        { cameraAdmissions.invalidate()?.invoke() },
    ) }
    private val addressScans by lazy { AndroidVaultAddressScan(
        nativeVault, SystemVaultScheduler(), { isForeground }, { cameraAdmissions.hasOwner },
        { rustAdmission.transition { NativeBridge.beginAddressScan() } },
        { address -> NativeBridge.classifyAddressCandidate(address) },
        { handle -> rustAdmission.transition { cameraAdmissions.beginScan(handle, CameraPurpose.RECEIVE_ADDRESS) } },
        { handle -> rustAdmission.transition { cameraAdmissions.clearHandle(handle)?.invoke() } },
        { handle -> rustAdmission.transition { NativeBridge.cancelNativeHandle(handle) } },
        { id, userCancelled -> addressPrivacyId = id; revokeScan("addressScan", id, userCancelled) },
        { coverReviewDisplay() },
        { NativeBridge.signerNetwork() }, RustPrivateWork(RustPrivateWork.ADDRESS_SCAN),
        { id -> checkNotNull(nativeScope?.takeIf { it.kind == ScopeKind.ADDRESS && it.id == id }?.owner?.privateWork) },
    ) }
    internal open fun signingRoundNative(): SigningRoundNative = DirectSigningRoundNative

    private val sharedSpends: AndroidSharedSpendCoordinator by lazy { AndroidSharedSpendCoordinator(
        SystemVaultScheduler(), nativeVault, { isForeground },
        { handle -> rustAdmission.transition { cameraAdmissions.beginScan(handle, CameraPurpose.SHARED_SPEND) } },
        { handle -> rustAdmission.transition { cameraAdmissions.clearHandle(handle)?.invoke() } },
        { value -> deliverSharedSpendEvent(value) },
        beginKeepAwake = requestKeepAwake::begin,
        endKeepAwake = { requestKeepAwake.end(it) },
        approvalPresentationClear = frozenPreview::absent,
        native = signingRoundNative(),
    ) }
    private val unifiedScans: AndroidUnifiedScanCoordinator by lazy { AndroidUnifiedScanCoordinator(
        SystemVaultScheduler(),
        object : UnifiedScanNative {
            override fun begin() = rustAdmission.transition { NativeBridge.unifiedScanBegin() }
            override fun messageType(fragment: ByteArray) = NativeBridge.urMessageType(fragment)
            override fun classifyAddress(address: ByteArray) = rustAdmission.transition { NativeBridge.classifyAddressCandidate(address) }
            override fun selectedNetwork() = rustAdmission.transition { NativeBridge.signerNetwork() }
            override fun adoptAddress(neutral: ByteArray, address: ByteArray) = rustAdmission.transition { NativeBridge.unifiedScanAdoptAddress(neutral, address) }
            override fun adoptRound(neutral: ByteArray, fragment: ByteArray) = rustAdmission.transition { NativeBridge.unifiedScanAdoptRound(neutral, fragment) }
            override fun cancel(neutral: ByteArray) = rustAdmission.transition { NativeBridge.cancelNativeHandle(neutral) }
        },
        object : UnifiedScanTarget {
            override fun round(id: String, round: UnifiedRoundAdoption, capture: ScanCaptureRecord,
                activate: Boolean): Result<Map<String, Any?>> = rustAdmission.transition {
                sharedSpends.adoptUnifiedRound(id, round, capture, activate).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle, "phase" to "scanning",
                        "replacementCandidate" to false, "signingRound" to true)
                }
            }
            override fun address(id: String, lease: NativeLease, address: ByteArray,
                stop: UnifiedStoppedTransfer, network: Int): Result<Map<String, Any?>> = rustAdmission.transition {
                val parentWork = nativeScope?.takeIf { it.id == id }?.owner?.privateWork
                    ?: throw VaultFailure(VaultFailureCode.STORAGE)
                addressScans.adoptCandidate(id, lease, address, stop, network, parentWork).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle)
                }
            }
            override fun current(id: String, selection: String, handle: String) = when (selection) {
                "request" -> sharedSpends.ownsUnifiedRound(id, handle)
                "address" -> addressScans.owns(id, handle)
                else -> false
            }
            override fun cameraStopped(id: String, handle: String) = rustAdmission.transition {
                sharedSpends.ownsUnifiedRound(id, handle) && sharedSpends.cameraStopped(handle)
            }
            override fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean, completion: (Result<Unit>) -> Unit) {
                // Address adoption can already have started retirement; its
                // exact alias must still join the outstanding native cleanup.
                val owned = handle != null && when (selection) {
                    "address" -> addressScans.ownsHandle(handle)
                    else -> current(id, selection, handle)
                }
                if (!owned) { completion(Result.success(Unit)); return }
                if (selection == "request") {
                    sharedSpends.terminateRound(id) { completion(it.map { Unit }) }
                } else addressScans.cancelAndDrain(id, userCancelled, completion)
            }
            override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                if (selection == "request") completion(Result.success(Unit))
                else addressScans.acknowledgeHidden(id) {
                    if (it.isSuccess) clearScanPrivacy(ScopeKind.ADDRESS, id)
                    completion(it.map { Unit })
                }
            }
        },
        { isForeground },
        { handle -> rustAdmission.transition { cameraAdmissions.beginScan(handle, CameraPurpose.UNIFIED) } },
        { handle, completion -> cameraAdmissions.stopUnified(handle) { stopped -> rustAdmission.transition { completion(stopped) } } },
        { receipt -> rustAdmission.transition { cameraAdmissions.retireUnifiedStop(receipt) } },
        { id, selection -> rustAdmission.transition {
            val scope = nativeScope?.takeIf { it.id == id && it.kind == ScopeKind.UNIFIED && it.owner.isCurrent }
                ?: throw VaultFailure(VaultFailureCode.STORAGE)
            scope.kind = if (selection == "request") ScopeKind.SHARED_SPEND else ScopeKind.ADDRESS
        } },
        { value -> accountChannel?.invokeMethod("unifiedScanEvent", value) },
        { id, userCancelled -> unifiedPrivacyId = id; revokeScan("unifiedScan", id, userCancelled) },
        { coverReviewDisplay() },
        { id, verified ->
            nativeScope?.takeIf { it.id == id }?.let { scope -> finishScope(scope, verified) { clearUnifiedPrivacy(id) } }
        },
        beginKeepAwake = requestKeepAwake::begin,
        endKeepAwake = { requestKeepAwake.end(it) },
        captureForSource = { id, handle, generation -> currentCapture?.takeIf {
            it.source.id == id && it.source.handle == handle && it.source.generation == generation
        } },
        installConsumer = { record, binding ->
            currentCapture === record && cameraAdmissions.transferConsumer(record.source.admission, binding.handle) != null &&
                record.rebindSelectedConsumer(binding)
        },
        releaseCapture = ::releaseCaptureSlot,
    ) }
    private val frozenPreview by lazy { AndroidFrozenPreviewHandoff(
        SystemVaultScheduler(),
        { findViewById<ViewGroup>(android.R.id.content) },
        { id -> nativeScope?.takeIf { it.id == id && it.owner.isCurrent && isForeground }?.owner },
        { appPrivacyCover.held },
        { id, _ ->
            if (unifiedScans.owns(id)) unifiedScans.presentationFailure(id)
            else nativeScope?.takeIf { it.id == id }?.let { scope ->
                if (scope.kind == ScopeKind.SHARED_SPEND) {
                    sharedSpends.terminateRound(id) { }
                    deliverSharedSpendEvent(sharedSpendError(id, "unavailable"))
                } else if (scope.kind == ScopeKind.ADDRESS) addressScans.interrupt()
            }
        },
    ) }
    private fun deliverSharedSpendEvent(value: Map<String, Any?>) = runOnUiThread {
        if (value["kind"] == "selectedScanStateChanged") {
            accountChannel?.invokeMethod("selectedScanStateChanged", value.filterKeys { it != "kind" })
            return@runOnUiThread
        }

        val phase = value["phase"] as? String
        val id = value["id"] as? String
        if (id != null && unifiedScans.passiveSelection(id)) return@runOnUiThread
        if (phase in setOf("revoked", "error") && id != null) {
            if (nativeScope?.let { it.kind == ScopeKind.SHARED_SPEND && it.id == id } != true) {
                accountChannel?.invokeMethod("sharedSpendEvent", value)
                return@runOnUiThread
            }
            sharedDisplayId?.let(qrPresentation::revoke)
            sharedDisplayId = null
            if (sharedSpends.hasOwner) accountChannel?.invokeMethod("sharedSpendEvent", value)
            else finishScope(ScopeKind.SHARED_SPEND, id, !sharedSpends.hasCleanupFault) {
                accountChannel?.invokeMethod("sharedSpendEvent", value)
            }
        } else accountChannel?.invokeMethod("sharedSpendEvent", value)
    }
    internal open fun createNativeVault(
        admission: AndroidRustAdmission, owner: () -> AndroidVaultStorageGate.Owner,
        onAdmission: () -> Unit,
    ): AndroidVaultCoordinator = AndroidVaultCoordinator.forActivity(
        this, admission, owner, onAdmission,
    )

    /** Coordinator captures this exact binding while admitting its native reservation. */
    internal fun credentialForNativeOwner(owner: AndroidVaultStorageGate.Owner): CredentialOperationOwner? =
        nativeScope?.takeIf { it.owner === owner }?.credential

    internal open fun createRecoveryNative(resetIfOwned: () -> Boolean): RecoveryNative =
        DirectRecoveryNative(resetIfOwned)
    internal open fun resetNativeOwner(): Boolean = NativeBridge.resetOwner()

    internal open fun inspectNativeInventory(): AndroidVaultInventory = AndroidMultiWalletStore.inventory(this)
    internal open fun inspectNativeCapacityReached(): Boolean =
        AndroidMultiWalletStore.capacityReached(this)
    internal open fun inspectOwnedNativeCapacityReached(
        owner: AndroidVaultStorageGate.Owner,
    ): Boolean = AndroidMultiWalletStore.capacityReachedForOwner(applicationContext, owner)
    internal open fun inspectOwnedNativeInventory(owner: AndroidVaultStorageGate.Owner): AndroidVaultInventory =
        AndroidMultiWalletStore.inventoryForOwner(applicationContext, owner)
    internal open fun beginNativeWalletAddition(current: () -> Boolean) =
        WalletNative.beginAdditionTransfer(current)
    internal open fun claimNativeWalletAdditionRecovery() =
        WalletNative.claimAdditionRecovery()
    internal open fun renewNativeWalletAddition(attempt: ByteArray, owner: AndroidVaultStorageGate.Owner) =
        AndroidMultiWalletStore.renewAdditionRecovery(applicationContext, owner, attempt)
    internal open fun revokeNativeWalletAddition(current: () -> Boolean = { true }) =
        WalletNative.lockUntilSettled(current)
    internal open fun inspectCapabilities(): Map<String, Any> = CapabilityProbe(applicationContext).probe()
    internal open fun createQrCameraViewFactory(messenger: BinaryMessenger): PlatformViewFactory =
        QrCameraViewFactory(this, messenger)

    private var recoveryOwner: AndroidRecoveryOwner? = null
    private var walletFlow:AndroidWalletFlow?=null
    private var walletFlowId:String?=null
    private var walletFlowKind:Int?=null
    private class BiometricConfigurationOwner(
        val result: MethodChannel.Result,
        val binding: WalletCredentialBinding,
        val wasConfigured: Boolean,
        val signingPolicy: WalletSigningPolicy? = null,
    ) {
        val settled = java.util.concurrent.atomic.AtomicBoolean(false)
        var revoked = false
        var authorization = ByteArray(0)
        var authorizationDeadline: Long? = null
        val publicationLifetime = AndroidVaultLifetime { SystemClock.elapsedRealtime() }.also { it.resume() }
        var publicationTicket: AndroidVaultLifetime.Ticket? = null
        var policyCommitted = false
        var authorizationExpiry: Runnable? = null
        val attemptState = BiometricConfigurationAttemptState()
        var credentialOverlay: CredentialSecurityOwner? = null
        var operation: CredentialOperationOwner? = null
        var prompt: AutoCloseable? = null
        var promptGeneration = 0L
        var scope: NativeScope? = null
        var selectedSession: ByteArray? = null
        var removalFallback: AndroidVaultBiometrics.Outcome? = null
        var biometricCommitted = false
    }
    private var biometricConfiguration: BiometricConfigurationOwner? = null
    private var vaultInspectEpoch=0L
    private var wordDisplay: WordDisplayOwner? = null
    private var phraseAuthorizationReady: (() -> Unit)? = null
    private var extraWordInput: ExtraWordInputOwner? = null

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
                !isForeground || !screenIsInteractive() -> { fail(VaultFailureCode.INACTIVE); return }
                appPrivacyCover.held -> { fail(VaultFailureCode.UNAVAILABLE); return }
                custodyFault -> { fail(VaultFailureCode.STORAGE); return }
                custodyBusy || extraWordInput?.hasWork == true -> { fail(VaultFailureCode.BUSY); return }
            }
            val scope = try { reserveScope(ScopeKind.PASSPHRASE, id) }
                catch (error: Exception) { reply(ExtraWordInputOwner.failure(id, error)); return }
            var reported = false
            val owner = ExtraWordInputOwner(id, nativeVault, { isForeground && screenIsInteractive() }) { outcome ->
                if (!reported) {
                    reported = true
                    finishScope(scope, verifiedCustodyCleanup(outcome, nativeVault.hasCleanupFault)) {
                        appPrivacyCover.reconsiderSafety()
                    }
                }
            }
            extraWordInput = owner
            scope.committed = true
            try { owner.begin(reply) }
            catch (error: Exception) {
                owner.close { reply(ExtraWordInputOwner.failure(id, error)) }
            }
            return
        }
        val owner = extraWordInput?.takeIf { it.id == id }
        if (owner == null) {
            if (method == "extraWord.cancel" && !custodyFault)
                reply(mapOf("version" to 1, "id" to id, "status" to "absent"))
            else fail(VaultFailureCode.CANCELLED)
            return
        }
        when (method) {
            "extraWord.submit" -> {
                if (appPrivacyCover.held) {
                    owner.close { fail(VaultFailureCode.INACTIVE) }
                } else owner.submit(fields, reply)
            }
            "extraWord.await" -> owner.awaitOpened(reply)
            "extraWord.cancel" -> {
                if (custodyFault) { fail(VaultFailureCode.STORAGE); return }
                owner.close { outcome ->
                    if (outcome.isFailure) fail(VaultFailureCode.STORAGE)
                    else reply(mapOf("version" to 1, "id" to id, "status" to "closed"))
                }
            }
            else -> fail(VaultFailureCode.STORAGE)
        }
    }
    private var phraseStarting = false
    private var phraseFault = false
    private var recoveryStarting = false
    private var recoveryFault = false
    private var accountRevealId: String? = null
    private var accountObservation: AccountRevealObservationOwner? = null
    private var accountDisplayId: String? = null
    private var sharedDisplayId: String? = null
    private var accountChannel: MethodChannel? = null
    private val securityLogObserver by lazy { AndroidWalletSecurityLogObserver(this) }
    private val accountHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var addressPrivacyId: String? = null
    private var unifiedPrivacyId: String? = null
    private val custodyFault get() = currentCapture?.hasCleanupFault == true || AndroidVaultStorageGate.process.hasCleanupFault || recoveryFault || phraseFault || wordDisplay?.cleanupUncertain == true || nativeVault.hasCleanupFault || sharedSpends.hasCleanupFault || addressScans.hasCleanupFault || unifiedScans.hasCleanupFault
    private val custodyUnavailable get() = walletFlow != null || biometricConfiguration != null || sessionSelection.isDraining() || AndroidVaultStorageGate.process.hasForeignOwner(nativeScope?.owner) || AndroidVaultStorageGate.process.removalPending || AndroidVaultStorageGate.process.hasCleanupFault || nativeVault.isBusy || recoveryStarting || setupBeginPending || setupFlow != null || recoveryOwner != null || phraseStarting || wordDisplay?.isTerminal == false || extraWordInput?.hasWork == true || accountRevealId != null || accountDisplayId != null || recoveryFault || phraseFault || nativeVault.hasCleanupFault
    private val custodyBusy get() = frozenPreview.hasOwner || custodyUnavailable || sharedSpends.hasOwner || sharedSpends.hasCleanupFault ||
        addressScans.hasOwner || addressScans.hasCleanupFault || addressPrivacyId != null || unifiedScans.hasOwner || unifiedPrivacyId != null
    internal open fun recoveryCustodyFault(): Boolean = custodyFault
    internal open fun recoveryCustodyBusy(): Boolean = custodyBusy
    @Volatile private var isForeground = false
    private val cameraPermission = AndroidCameraPermissionGate(AndroidVaultStorageGate.process)

    private fun runtimeNetworkState(): Map<String, Any> {
        val bytes = NativeBridge.networkState()
        require(bytes.size == 16)
        val packet = java.nio.ByteBuffer.wrap(bytes)
        require(packet.int == 0)
        val network = packet.int
        val epoch = packet.long
        require(network in setOf(1, 2) && epoch > 0)
        return mapOf("version" to 1, "network" to network, "epoch" to epoch)
    }

    internal fun switchNetwork(target: VaultNetwork, expectedSession: ByteArray, result: MethodChannel.Result) {
        val credentialAdmission = result as? CredentialOperationAdmission
        if (credentialAdmission == null) {
            expectedSession.fill(0)
            result.error("vault_unavailable", "Network authorization is unavailable.", null)
            return
        }
        if (!isForeground || custodyBusy || nativeScope != null || cameraAdmissions.hasOwner) {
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
                val observed = inspectOwnedNativeInventory(scope.owner)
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
                val status = rustAdmission.transition { NativeBridge.networkSwitchCommit(checkNotNull(token)) }
                if (status != 0) throw VaultFailure(if (status == 4) VaultFailureCode.BUSY else VaultFailureCode.NATIVE)
                token?.fill(0); token = null
            } catch (error: Exception) { terminal = error }
            var released = true
            token?.let { owned ->
                released = rustAdmission.transition { NativeBridge.networkSwitchCancel(owned) } in setOf(0, 2, 6)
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
            nativeVault.cancel { cleanup ->
                if (cleanup.isFailure) finish(VaultFailure(VaultFailureCode.STORAGE))
            }
        }) } catch (failure: Exception) {
            finish(failure); return
        }
        probeExecutor.execute {
            val staged = runCatching {
                if (!scope.owner.isCurrent) throw VaultFailure(VaultFailureCode.CANCELLED)
                if (!sessionCurrent()) throw VaultFailure(VaultFailureCode.CANCELLED)
                val observed = inspectOwnedNativeInventory(scope.owner)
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
            runOnUiThread {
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
                    else if (needsRead == 1) nativeVault.prepareNetworkEntry(checkNotNull(token)) {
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
                nativeVault.authorizeNetworkSwitch(checkNotNull(token), deadline) { outcome ->
                    if (outcome.isFailure) finish(outcome.exceptionOrNull())
                    else beginSwitch()
                }
            }
        }
    }

    private fun startAddressScanOwned(id: String, result: MethodChannel.Result) {
        val scope = try { reserveScope(ScopeKind.ADDRESS, id) }
            catch (error: Exception) {
                result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Scan is unavailable now.", null)
                return
            }
        scope.committed = true
        try { addressScans.start(id) { scan ->
            val outcome = scan.map { value -> value.handle }
            fun deliver() = outcome.fold(
                { accepted ->
                    result.success(buildMap {
                        put("version", 1); put("id", id); put("handle", accepted)
                    })
                },
                { error -> result.error("vault_${((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT)}", "Scan did not complete.", null) },
            )
            if (!addressScans.hasOwner) finishScope(scope, !custodyFault, ::deliver)
            else if (runCatching(::deliver).isFailure) {
                // No start response reached Flutter, so no scan camera/review
                // was admitted there. Close exact native state before releasing.
                fun closed(cleanup: Result<Boolean>) {
                    if (cleanup.isSuccess) clearScanPrivacy(ScopeKind.ADDRESS, id)
                    finishScope(scope, cleanup.isSuccess && !custodyFault)
                }
                val unpublished = outcome.isFailure || outcome.getOrNull()?.let { accepted ->
                    addressScans.allowsCamera(accepted)
                } == true
                if (!unpublished) {
                    addressScans.cancel(id)
                    finishScope(scope, false)
                    return@start
                }
                addressScans.cancel(id)
                addressScans.acknowledgeHidden(id, ::closed)
            }
        } } catch (_: Throwable) {
            finishScope(scope, false) { result.error("vault_storage", "Scan ownership was not confirmed.", null) }
        }
    }

    private fun clearScanPrivacy(kind: ScopeKind, id: String) {
        if (kind == ScopeKind.ADDRESS && addressPrivacyId == id) addressPrivacyId = null
        if (addressPrivacyId == null && unifiedPrivacyId == null) appPrivacyCover.reconsiderSafety()
    }

    internal fun startAddressScan(id: String, result: MethodChannel.Result) =
        startAddressScanOwned(id, result)

    internal fun startSharedSpend(id: String, result: MethodChannel.Result) {
        val retained = nativeScope?.takeIf { it.kind == ScopeKind.SHARED_SPEND && it.id == id && sharedSpends.ownsRound(id) }
        val scope = try { retained ?: reserveScope(ScopeKind.SHARED_SPEND, id) }
        catch (error: Exception) {
            result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Signing scan is unavailable now.", null)
            return
        }
        scope.committed = true
        val started = runCatching { rustAdmission.transition { sharedSpends.startRound(id) } }
            .getOrElse { Result.failure(VaultFailure(VaultFailureCode.NATIVE)) }
        started.fold(
            { started -> result.success(mapOf(
                "version" to 1, "id" to id, "handle" to started.handle,
                "phase" to "scanning", "replacementCandidate" to started.replacementCandidate,
                "signingRound" to true,
            )) },
            { failure ->
                val deliver = {
                    result.success(sharedSpendError(id, (failure as? VaultFailure) ?: VaultFailure(VaultFailureCode.NATIVE)))
                }
                if (sharedSpends.hasOwner) deliver() else finishScope(scope, !sharedSpends.hasCleanupFault, deliver)
            },
        )
    }

    private fun handleRoundCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        val source = call.arguments as? Map<*, *>
        val id = source?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
        val round = id != null && sharedSpends.ownsRound(id)
        val handle = source?.get("handle") as? String
        val capturedRound = id != null && currentCapture?.let { record ->
            val binding = record.selectedBinding
            val scope = nativeScope
            record.source.id == id && binding?.transportBounds == SelectedScanTransportBounds.ROUND &&
                scope?.kind == ScopeKind.SHARED_SPEND && scope.id == id &&
                record.source.rootGeneration == scope.captureRootGeneration
        } == true
        val selected = when (call.method) {
            "startSigningScan" -> true
            "acknowledgeSigningScanHidden" -> round ||
                (id != null && handle != null && sharedSpends.ownsUnifiedRound(id, handle)) ||
                capturedRound
            "concealSharedSpendResponse", "redisplaySharedSpendResponse",
            "cancelSharedSpendReview" -> round
            // Terminal cleanup remains a recognized, exact-id operation after
            // onPause has already retired the native owner and capture.
            "terminateSigningOperation" -> true
            "finishSharedSpend" -> round
            "cancelSigningScan" -> true
            else -> false
        }
        if (!selected) return false
        fun invalid() = result.error("invalid_argument", "Invalid signing request.", null)
        fun failed(error: Throwable) {
            val failure = error as? VaultFailure
            val code = failure?.code ?: VaultFailureCode.NATIVE
            if (failure?.nativeStatus != null) {
                val fields = mutableMapOf<String, Any?>("nativeStatus" to failure.nativeStatus)
                failure.diagnostic?.let { fields["diagnostic"] = it.wire() }
                result.error("vault_native_status", "The signing request did not complete.", fields)
                return
            }
            result.error(vaultChannelCode(code), vaultChannelMessage(code, "The signing request did not complete."),
                (error as? VaultFailure)?.diagnostic?.wire())
        }
        fun reply(value: Map<String, Any?>) {
            val next = value["ownerId"] as? String
            if (next != null && id != null) {
                nativeScope?.takeIf { it.kind == ScopeKind.SHARED_SPEND && it.id == id }?.id = next
            }
            (value["displayId"] as? String)?.let { sharedDisplayId = it }
            result.success(value)
        }
        fun exact(vararg extras: String) = source?.keys == (setOf("version", "id") + extras)
        if (id == null) { invalid(); return true }
        val cleanupId = if (call.method == "cancelSigningScan") {
            (source?.get("handle") as? String)?.let { sharedSpends.roundScanCleanupOwner(id, it) } ?: id
        } else id
        val cleanupScope = nativeScope?.takeIf { it.kind == ScopeKind.SHARED_SPEND && it.id == cleanupId }
        fun finishClosed(delivery: () -> Unit) {
            if (cleanupScope != null) finishScope(cleanupScope, !sharedSpends.hasCleanupFault, delivery)
            else delivery()
        }
        if (unifiedScans.passiveSelection(id) && call.method !in setOf(
                "cancelSigningScan", "cancelSharedSpendReview", "terminateSigningOperation")) {
            failed(VaultFailure(VaultFailureCode.BUSY)); return true
        }
        if (cleanupScope != null && call.method in setOf("cancelSigningScan", "cancelSharedSpendReview", "terminateSigningOperation") &&
            !frozenPreview.clear(id)) { failed(VaultFailure(VaultFailureCode.STORAGE)); return true }
        when (call.method) {
            "startSigningScan" -> {
                when {
                    !exact() -> invalid()
                    !isForeground -> result.success(sharedSpendError(id, "inactive"))
                    custodyFault -> result.success(sharedSpendError(id, "storage"))
                    (custodyBusy && !round) || cameraAdmissions.hasOwner -> result.success(sharedSpendError(id, "busy"))
                    ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                        result.success(sharedSpendError(id, "camera_permission"))
                    else -> startSharedSpend(id, result)
                }
            }
            "acknowledgeSigningScanHidden" -> {
                val handle = source?.get("handle") as? String
                if (!exact("handle") || handle == null || !CameraFramePolicy.isValidHandle(handle)) invalid()
                else if (!retireDirectCapture(id, handle)) failed(VaultFailure(VaultFailureCode.STORAGE))
                else {
                    val scope = cleanupScope
                    if (scope == null) failed(VaultFailure(VaultFailureCode.CANCELLED))
                    else {
                        val acquired = runCatching { scope.owner.acquireUse() }
                        val use = acquired.getOrNull()
                        if (use == null) failed(checkNotNull(acquired.exceptionOrNull()))
                        else try {
                            sharedSpends.acknowledgeRoundHidden(id, handle,
                                { nativeScope === scope && scope.owner.isCurrent && scope.id == id }) { outcome ->
                                if (outcome.isFailure && !sharedSpends.hasOwner && nativeScope === scope) {
                                    // Native terminal cleanup is confirmed. Release this use before
                                    // closing its exact root, whose drain may wait for the use.
                                    use.close()
                                    finishScope(scope, !sharedSpends.hasCleanupFault) { outcome.fold(::reply, ::failed) }
                                } else try { outcome.fold(::reply, ::failed) } finally { use.close() }
                            }
                        } catch (error: Throwable) {
                            use.close()
                            throw error
                        }
                    }
                }
            }
            "finishSharedSpend" -> {
                val review = source?.get("reviewId") as? String
                val binding = source?.get("binding") as? String
                if (!exact("reviewId", "binding") || review == null || !CameraFramePolicy.isValidHandle(review) ||
                    binding == null || !CameraFramePolicy.isValidHandle(binding)) invalid()
                else {
                    val admission = result as? CredentialOperationAdmission
                    val scope = cleanupScope
                    if (admission == null || scope == null) failed(VaultFailure(VaultFailureCode.CANCELLED))
                    else sharedSpends.finishRound(id, review, binding, admitted = {
                        scope.credential = admission.admit(
                            { nativeScope === scope && scope.owner.isCurrent && scope.id == id },
                            {
                                if (nativeScope === scope && scope.id == id) nativeVault.cancel { cleanup ->
                                    if (cleanup.isFailure) result.error("vault_storage", null, null)
                                }
                            })
                    }) { it.fold(::reply, ::failed) }
                }
            }
            "concealSharedSpendResponse" -> {
                val display = source?.get("displayId") as? String
                if (!exact("displayId") || display == null || !CameraFramePolicy.isValidHandle(display)) invalid()
                else {
                    sharedSpends.concealRound(id, display) { concealed ->
                        if (concealed) { qrPresentation.revoke(display); if (sharedDisplayId == display) sharedDisplayId = null }
                        result.success(mapOf("version" to 1, "id" to id, "status" to if (concealed) "hidden" else "absent"))
                    }
                }
            }
            "redisplaySharedSpendResponse" -> if (!exact()) invalid() else sharedSpends.redisplayRound(id).fold(::reply, ::failed)
            "cancelSigningScan" -> {
                val handle = source?.get("handle") as? String
                if (sharedSpends.hasCleanupFault) failed(VaultFailure(VaultFailureCode.STORAGE))
                else if (exact() && !round && !capturedRound) {
                    finishClosed { result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false).wire(id)) }
                }
                else if (exact("handle") && handle != null && CameraFramePolicy.isValidHandle(handle) &&
                    !round && !capturedRound && nativeScope == null && !sharedSpends.hasOwner &&
                    !sharedSpends.hasCleanupFault && currentCapture?.let { record ->
                        record.source.id == id && record.closedAndDrained && record.presentationReleased &&
                            !record.hasCleanupFault && (record.selectedBinding?.handle ?: record.source.handle) == handle &&
                            (record.source.admission.purpose == CameraPurpose.SHARED_SPEND ||
                                record.selectedBinding?.transportBounds == SelectedScanTransportBounds.ROUND)
                    } == true) {
                    result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false).wire(id))
                }
                else if (!exact("handle") || handle == null || !CameraFramePolicy.isValidHandle(handle) ||
                    (!round && !capturedRound && cleanupId == id && !sharedSpends.ownsUnifiedRound(id, handle))) invalid()
                else if (cleanupScope != null && currentCapture?.let { it.source.rootGeneration == cleanupScope.captureRootGeneration &&
                    it.source.id == id && (it.selectedBinding?.handle ?: it.source.handle) != handle } == true &&
                    !sharedSpends.ownsUnifiedRound(id, handle)) {
                    result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false).wire(id))
                }
                else {
                    val scope = cleanupScope
                    val acquired = runCatching { scope?.owner?.acquireUse() }
                    if (acquired.isFailure) failed(checkNotNull(acquired.exceptionOrNull()))
                    else {
                        val use = acquired.getOrNull()
                        val capture = currentCapture
                        val ownerCurrent = {
                            scope != null && nativeScope === scope && scope.owner.isCurrent &&
                                scope.id == cleanupId && currentCapture === capture &&
                                capture?.hasCleanupFault != true
                        }
                        try {
                            joinCaptureCancellation<SigningScanCancelOutcome>(id, handle, { record, done ->
                                if (record != null) sharedSpends.cancelCapturedRoundScan(id, handle, record, ownerCurrent, done)
                                else sharedSpends.cancelRoundScan(id, handle, ownerCurrent, done)
                            }) { outcome ->
                                // Revalidate after BOTH cleanup halves settle, while the
                                // exact storage use still fences this delivery. Failures
                                // remain failures; only successful retention is reconciled.
                                val reconciled = try {
                                    outcome.fold({ cancelled ->
                                        if (capture?.hasCleanupFault == true) Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                                        else sharedSpends.reconcileRoundScanCancellation(id, handle, cancelled, ownerCurrent)
                                    }, { Result.failure(it) })
                                } finally { use?.close() }
                                reconciled.fold({ cancelled ->
                                    val deliver = { result.success(cancelled.wire(id)) }
                                    if (sharedSpends.hasOwner) deliver() else finishClosed(deliver)
                                }, ::failed)
                            }
                        } catch (error: Throwable) { use?.close(); failed(error) }
                    }
                }
            }
            "cancelSharedSpendReview" -> {
                val review = source?.get("reviewId") as? String
                if (!exact("reviewId") || review == null || !CameraFramePolicy.isValidHandle(review)) invalid()
                else sharedSpends.cancelRoundReview(id, review) { outcome -> outcome.fold(
                    { retained ->
                        val deliver = { result.success(mapOf("version" to 1, "id" to id, "status" to "cancelled", "retained" to retained)) }
                        if (sharedSpends.hasOwner) deliver() else finishClosed(deliver)
                    }, ::failed,
                ) }
            }
            "terminateSigningOperation" -> if (!exact()) invalid() else joinCaptureCancellation(id, null,
                { _, done -> sharedSpends.terminateRound(id, done) }) { outcome -> outcome.fold(
                { closed ->
                    val deliver = { result.success(mapOf("version" to 1, "id" to id, "status" to if (closed) "closed" else "absent")) }
                    if (!closed && sharedSpends.hasOwner) deliver() else finishClosed {
                        sharedDisplayId?.let(qrPresentation::revoke); sharedDisplayId = null
                        deliver()
                    }
                }, ::failed,
            ) }
        }
        return true
    }

    private fun clearUnifiedPrivacy(id: String) {
        if (unifiedPrivacyId == id) unifiedPrivacyId = null
        if (unifiedPrivacyId == null && addressPrivacyId == null) appPrivacyCover.reconsiderSafety()
    }

    private fun handleAddressCloseCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("cancelVaultAddressScan", "acknowledgeVaultAddressScanHidden")) return false
        val id = VaultReviewScanRequest.parse(call.arguments)
        if (id == null) {
            result.error("invalid_argument", if (call.method == "cancelVaultAddressScan")
                "Invalid address cancellation." else "Invalid hidden acknowledgement.", null)
            return true
        }
        if (call.method == "cancelVaultAddressScan") {
            val scope = nativeScope?.takeIf { it.kind == ScopeKind.ADDRESS && it.id == id }
            if (scope == null) { result.success(mapOf("version" to 1, "status" to "absent")); return true }
            val owned = addressScans.hasOwner
            joinCaptureCancellation(id, null, { _, done -> addressScans.cancelAndDrain(id, userCancelled = true) { done(it.map { owned }) } }) { cleanup ->
                cleanup.fold({ result.success(mapOf("version" to 1, "status" to if (it) "revoked" else "absent")) },
                    { result.error("vault_storage", "Private address closure was not confirmed.", null) })
            }
        } else {
            val scope = nativeScope?.takeIf { it.kind == ScopeKind.ADDRESS && it.id == id }
            addressScans.acknowledgeHidden(id) { cleanup ->
                // Check the capture against its live scope before terminal
                // delivery releases that scope for the next observation.
                val captureClosed = cleanup.isSuccess && retireDirectCapture(id)
                val deliver = {
                    if (cleanup.isFailure) result.error("vault_storage", "Private address closure was not confirmed.", null)
                    else if (!captureClosed || scope?.owner?.privateWork?.faulted == true) result.error("vault_storage", "Camera closure was not confirmed.", null)
                    else result.success(mapOf("version" to 1, "status" to if (cleanup.getOrThrow()) "closed" else "absent"))
                }
                if (captureClosed) clearScanPrivacy(ScopeKind.ADDRESS, id)
                if (scope != null) finishScope(scope, captureClosed, deliver) else deliver()
            }
        }
        return true
    }

    private fun handleScanPresentationCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method != "acknowledgeScanPresentation") return false
        val command = UnifiedScanCommand.parse(call.method, call.arguments)
        if (command == null) { result.error("invalid_argument", "Invalid scan presentation.", null); return true }
        val record = currentCapture?.takeIf { it.source.id == command.id }
        val scope = nativeScope?.takeIf { it.id == command.id && it.captureRootGeneration == record?.source?.rootGeneration }
        val hidden = record != null && (scope != null || record.presentationReleased) && record.acknowledgeHidden(command.id, command.handle!!, command.selection!!) && releaseCaptureSlot(record)
        if (hidden) result.success(mapOf("version" to 1, "id" to command.id, "handle" to command.handle,
            "selection" to command.selection, "status" to "hidden"))
        else result.error("vault_storage", "Scan presentation closure was not confirmed.", null)
        return true
    }

    private fun handleUnifiedCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in UnifiedScanCommand.methods) return false
        val command = UnifiedScanCommand.parse(call.method, call.arguments)
        if (command == null) { result.error("invalid_argument", "Invalid scan request.", null); return true }
        fun failed(failure: Throwable) {
            val code = when (failure) {
                is VaultFailure -> failure.code
                is VaultBeginRejection -> failure.code
                else -> VaultFailureCode.STORAGE
            }
            result.error(vaultChannelCode(code), vaultChannelMessage(code, "Scan did not complete."), null)
        }
        fun deliver(outcome: Result<Map<String, Any?>>) {
            outcome.fold({ value ->
                try { result.success(value) }
                catch (_: Exception) { unifiedScans.unpublished(command.id) }
            }, ::failed)
        }
        when (call.method) {
            "startUnifiedScan" -> {
                val failure = when {
                    !isForeground -> VaultFailureCode.INACTIVE
                    custodyFault -> VaultFailureCode.STORAGE
                    custodyBusy || cameraAdmissions.hasOwner -> VaultFailureCode.BUSY
                    else -> null
                }
                if (failure != null) failed(VaultFailure(failure))
                else if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                    result.error("vault_camera_permission", "Camera permission is required.", null)
                } else {
                    val scope = try { reserveScope(ScopeKind.UNIFIED, command.id) }
                    catch (error: Exception) { failed(error); return true }
                    scope.committed = true
                    val started = rustAdmission.transition { unifiedScans.start(command.id, checkNotNull(command.purpose)) }
                    if (started.isFailure && !unifiedScans.hasOwner) finishScope(scope, !unifiedScans.hasCleanupFault)
                    deliver(started)
                }
            }
            "adoptUnifiedScan" -> rustAdmission.transition { unifiedScans.adopt(command, ::deliver) }
            "readSelectedScanState", "consumeSelectedScanState" -> {
                val record = currentCapture?.takeIf { it.source.id == command.id && it.selectedBinding?.handle == command.handle }
                val binding = record?.selectedBinding
                val mailbox = record?.selectedMailbox
                val value = runCatching { if (call.method == "readSelectedScanState") {
                    if (binding == null || mailbox == null) mapOf("version" to 1, "id" to command.id, "handle" to command.handle, "status" to "absent")
                    else mailbox.read(binding)
                } else if (binding == null || mailbox == null) mapOf("version" to 1, "id" to command.id,
                    "handle" to command.handle, "revision" to command.revision, "status" to "changed")
                else mailbox.consume(binding, command.revision!!)
                }
                value.fold(result::success, ::failed)
            }
            "acknowledgeUnifiedScanSelection" -> deliver(rustAdmission.transition { unifiedScans.selection(command) })
            "cancelUnifiedScan" -> rustAdmission.transition { unifiedScans.cancel(command, ::deliver) }
            "acknowledgeUnifiedScanCancelledHidden" -> rustAdmission.transition { unifiedScans.cancelledHidden(command, ::deliver) }
        }
        return true
    }

    private var retiredPasscodeChangeId: String? = null

    private fun presentWalletAction(kind: Int, id: String = randomPrivateId(),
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
            finishScope(scope, verifiedCustodyCleanup(outcome, nativeVault.hasCleanupFault)) { completion(outcome) }
        }
        if (previous != null) {
            if (kind != 3 || walletFlowKind != 3 || walletFlowId != id || retained == null) {
                completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
            }
            try {
                val child = admission.admit(
                    { nativeScope === retained && retained.owner.isCurrent && !isDestroyed && credentialFlutterEngine === engine },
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
            { nativeScope === scope && scope.owner.isCurrent && !isDestroyed && credentialFlutterEngine === engine },
            { if (walletFlowId == id && walletFlowKind == kind) walletFlow?.close() })
        } catch (error: Exception) { finishScope(scope, true) { completion(Result.failure(error)) }; return }
        scope.credential = child
        flow = AndroidWalletFlow(this, nativeVault, probeExecutor, kind, id, child,
            ownerCurrent = { nativeScope === scope && scope.owner.isCurrent && !isDestroyed && credentialFlutterEngine === engine }) {
            finish(flow, scope, it)
        }
        walletFlow = flow; walletFlowId = id; walletFlowKind = kind
        scope.committed = true
        flow.present()
    }
    internal fun presentRetirement(id: String, admission: CredentialOperationAdmission? = null,
        completion: (Result<VaultRetirementOutcome>) -> Unit) {
        presentWalletAction(5, id, admission = admission){outcome->
            completion(outcome.fold({Result.success(VaultRetirementOutcome.REMOVED)},{error->
                if((error as? VaultFailure)?.code==VaultFailureCode.CANCELLED)Result.success(VaultRetirementOutcome.CANCELLED)else Result.failure(error)
            }))
        }
    }

    internal fun handleBeginWalletAddition(arguments: Any?, result: MethodChannel.Result) {
        val painted = PresentationRequest.lockWallet(arguments)
        if (painted == null) {
            result.error("invalid_argument", "Invalid wallet lock request.", null)
            return
        }
        if (recoveryCustodyFault()) {
            result.error("vault_storage", "Custody cleanup was not confirmed.", null)
            return
        }
        if (!isForeground) {
            result.error("vault_inactive", "Wallet lock is unavailable now.", null)
            return
        }
        if (recoveryCustodyBusy() || nativeScope != null || cameraAdmissions.hasOwner) {
            result.error("vault_busy", "Wallet lock is unavailable now.", null)
            return
        }
        val owner = try {
            AndroidVaultStorageGate.process.reserveOwner()
        } catch (error: Exception) {
            result.error(
                vaultChannelCode(AndroidVaultStore.failureCode(error)),
                "Wallet lock is unavailable now.",
                null,
            )
            return
        }
        val admissionTicket = rustAdmission.ticket()
        fun current(): Boolean = owner.isCurrent && isForeground &&
            rustAdmission.isCurrent(admissionTicket)
        probeExecutor.execute {
            val capacity = runCatching { inspectOwnedNativeCapacityReached(owner) }
            runOnUiThread {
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
                        publishSessionRetirement(publicFramePainted = painted)
                        probeExecutor.execute {
                            var transfer = runCatching { beginNativeWalletAddition(::current) }
                            var lockConfirmed = transfer.isSuccess
                            if (transfer.isFailure && owner.isCurrent) {
                                lockConfirmed = runCatching {
                                    revokeNativeWalletAddition { owner.isCurrent }
                                }.isSuccess
                            } else if (transfer.isSuccess && !current()) {
                                lockConfirmed = runCatching {
                                    revokeNativeWalletAddition { owner.isCurrent }
                                }.isSuccess
                                transfer = Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
                            }
                            runOnUiThread {
                                val deliveredCurrent = current()
                                if (lockConfirmed) {
                                    if (painted && transfer.isSuccess && deliveredCurrent && !appPrivacyCover.held) appPrivacyCover.observeOperationSettlement(PrivacyInventory.OCCUPIED)
                                    else appPrivacyCover.observeInventory(PrivacyInventory.OCCUPIED)
                                } else {
                                    if (owner.isCurrent) owner.block()
                                    showWalletLockFailureGuidance()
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
                                            vaultChannelCode(failure.code)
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

    private var setupFlow: SetupFlowOwner? = null
    private var setupScope: NativeScope? = null
    private var setupReceipt: Map<String, Any>? = null
    private var setupReceiptSavingRevision: Long? = null
    private var setupReceiptCanAwaitCompletion = false
    private var setupBeginPending = false

    internal open fun setupBiometricAvailability() = AndroidVaultBiometrics.setupAvailability(this)
    internal open fun setupBiometricName() = AndroidVaultBiometrics.displayName(this)

    private fun interruptSetupFlow() {
        setupFlow?.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
    }

    /** Admission and its exact storage owner survive the public Flutter Lock page. */
    internal open fun admitSetupFlow(request: SetupFlowRequest, result: MethodChannel.Result) {
        val engine = credentialFlutterEngine
        when {
            !isForeground -> { setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE)); return }
            recoveryCustodyFault() -> { setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE)); return }
            setupFlow != null || recoveryCustodyBusy() -> { setupCallFailure(result, VaultFailure(VaultFailureCode.BUSY)); return }
        }
        val launch = checkNotNull(request.launch)
        val mode = launch.mode
        val profile = launch.profile
        val scope = try { reserveScope(ScopeKind.RECOVERY, java.util.UUID.randomUUID().toString()) }
            catch (error: Exception) { setupCallFailure(result, error); return }
        recoveryStarting = true
        var session: AndroidRecoverySession? = null
        var presented: AndroidRecoveryOwner? = null
        var owner: SetupFlowOwner? = null
        var reported = false
        var presentationFailure: Result<Unit>? = null
        var entryAuthorization: RecoveryEntryAuthorization? = null
        var additionAttempt: ByteArray? = null
        fun finish(outcome: Result<Unit>) {
            val verified = verifiedCustodyCleanup(outcome, recoveryCustodyFault())
            val actual = if (verified) outcome else Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            finishScope(scope, verified) {
                val current = owner
                if (current != null) {
                    current.recordQuizFailure((outcome.exceptionOrNull() as? VaultFailure)?.code)
                    if (current.quizProtected) wordDisplay?.takeIf { it.request.setup && it.request.id == current.id &&
                        it.request.generation == current.generation }?.close(wordDisplayEnd(actual.exceptionOrNull()))
                    // Receipt is published before callbacks can begin a successor.
                    if (setupFlow === current) { setupFlow = null; setupScope = null }
                    appPrivacyCover.reconsiderSafety()
                    if (actual.isSuccess) runCatching { recordSetupCompletion(mode) }
                    current.finish(actual) {
                        setupReceipt = it
                        setupReceiptSavingRevision = current.savingRevision
                        setupReceiptCanAwaitCompletion = presented?.acceptedCreateSave == true
                    }
                    idlePreferences.endSecret(current)
                    wordDisplay?.takeIf { it.request.setup && it.request.id == current.id &&
                        it.request.generation == current.generation }?.close(wordDisplayEnd(actual.exceptionOrNull()))
                    appPrivacyCover.wordBorrowSettled()
                } else setupCallFailure(result, actual.exceptionOrNull() ?: VaultFailure(VaultFailureCode.NATIVE))
                pendingSetupInterruption = RecoverySetupInterruption.confirmed(mode, actual, verified && nativeScope == null)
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
            probeExecutor.execute {
                val revoked = runCatching {
                    if ((outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED &&
                        isForeground && scope.owner.isCurrent && mayRetry) {
                        renewNativeWalletAddition(checkNotNull(additionAttempt), scope.owner)
                    } else revokeNativeWalletAddition { scope.owner.isCurrent }
                }.onFailure { runCatching { revokeNativeWalletAddition { scope.owner.isCurrent } } }
                runOnUiThread {
                    finish(if (revoked.isSuccess) outcome else Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
                }
            }
        }
        try {
            scope.committed = true
            val inventory = inspectOwnedNativeInventory(scope.owner)
            rustAdmission.transition {
                cameraAdmissions.invalidate()?.invoke()
                when (inventory.state) {
                    VaultInventoryState.EMPTY -> {
                        if (!resetNativeOwner()) throw VaultFailure(VaultFailureCode.STORAGE)
                        if (!WalletNative.lock()) throw VaultFailure(VaultFailureCode.BUSY)
                        entryAuthorization = RecoveryEntryAuthorization.EMPTY_STORE
                    }
                    VaultInventoryState.LOCKED -> {
                        additionAttempt = claimNativeWalletAdditionRecovery()
                        entryAuthorization = RecoveryEntryAuthorization.CLAIMED_ADDITION
                        if (!resetNativeOwner()) throw VaultFailure(VaultFailureCode.STORAGE)
                    }
                    else -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                }
            }
            val ownerTicket = rustAdmission.ticket()
            val recoveryNative = createRecoveryNative {
                rustAdmission.dispatch(ownerTicket) { resetNativeOwner() } ?: false
            }
            val setupWork = bindScopeWork(scope, RustPrivateWork.SETUP)
                ?: throw VaultFailure(VaultFailureCode.BUSY)
            if (!setupWork.phase(PrivateWorkPhase.RETAINED)) throw VaultFailure(VaultFailureCode.INACTIVE)
            val accepted = SetupFlowOwner(setupWork, request.id, setupBiometricName(), setupBiometricAvailability(),
                startNative = start@{ method, biometrics ->
                    try {
                        if (credentialFlutterEngine !== engine) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!scope.owner.isCurrent || recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
                        presented?.let {
                            it.restartCredential(checkNotNull(scope.credential), method, biometrics)
                            return@start
                        }
                        lateinit var overlay: AndroidRecoveryOwner
                        overlay = AndroidRecoveryOwner(privateWorkEffects, this, {
                            AndroidRecoverySession(recoveryNative, android.os.SystemClock::elapsedRealtime, mode)
                                .also { session = it }
                        }, profile, nativeVault, mode = mode,
                            setupMethod = method, setupUseBiometrics = biometrics,
                            safe = { credentialFlutterEngine === engine && scope.owner.isCurrent &&
                                isForeground && screenIsInteractive() && !isDestroyed && !isFinishing },
                            credentialAccepted = { checkNotNull(owner).credentialAccepted() },
                            credentialRewound = { checkNotNull(owner).rewindCredential() },
                            credentialCancelled = { checkNotNull(owner).returnToSetupChoice() },
                            publicPhase = { phase ->
                                val current = checkNotNull(owner)
                                if (setupFlow === current && !current.isTerminal) {
                                    if (!overlay.detachForPublic()) throw VaultFailure(VaultFailureCode.STORAGE)
                                    appPrivacyCover.reconsiderSafety()
                                    current.publishPublic(phase,
                                        if (phase == SetupBackupPhase.QUIZ_READY) overlay.quizRound else null,
                                        if (phase == SetupBackupPhase.QUIZ_READY) overlay.quizTriesLeft else null) { snapshot ->
                                        if (phase == SetupBackupPhase.WORDS_READY)
                                            installSetupWordDisplay(snapshot, scope, overlay, current)
                                    }
                                    if (!current.quizProtected) idlePreferences.endSecret(current)
                                    if (phase == SetupBackupPhase.RESTORE_INPUT) idlePreferences.beginSecret(current)
                                }
                            }) { outcome ->
                            if (recoveryOwner === overlay) recoveryOwner = null
                            if ((outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE) recoveryFault = true
                            report(outcome)
                        }
                        presented = overlay
                        recoveryOwner = overlay
                        overlay.start(checkNotNull(scope.credential))
                    } catch (error: Exception) {
                        val cleanup = runCatching { session?.close() }
                        val code = if (cleanup.isFailure) VaultFailureCode.STORAGE else AndroidVaultStore.failureCode(error)
                        if (code == VaultFailureCode.STORAGE) recoveryFault = true
                        presentationFailure = Result.failure(VaultFailure(code))
                        presented?.close() ?: report(checkNotNull(presentationFailure))
                    }
                },
                mode = mode,
                backupAction = { action ->
                    try {
                        if (credentialFlutterEngine !== engine) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!isForeground) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!scope.owner.isCurrent || recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
                        val overlay = checkNotNull(presented)
                        if (wordDisplay?.borrowed == true || !wordDisplaySafe(checkNotNull(engine)))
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
                        if (credentialFlutterEngine !== engine) throw VaultFailure(VaultFailureCode.INACTIVE)
                        if (!scope.owner.isCurrent || recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
                        checkNotNull(presented).resumeCredential(checkNotNull(scope.credential))
                    } catch (failure: Exception) {
                        presentationFailure = Result.failure(VaultFailure(AndroidVaultStore.failureCode(failure)))
                        presented?.close() ?: report(checkNotNull(presentationFailure))
                    }
                },
            )
            owner = accepted
            setupFlow = accepted
            setupScope = scope
            setupReceipt = null
            setupReceiptSavingRevision = null
            setupReceiptCanAwaitCompletion = false
            result.success(accepted.snapshot())
        } catch (error: Exception) {
            report(Result.failure(VaultFailure(AndroidVaultStore.failureCode(error))))
        } finally { recoveryStarting = false }
    }

    private fun setupCallFailure(result: MethodChannel.Result, error: Throwable) {
        val code = (error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
        result.error(vaultChannelCode(code), "Setup is unavailable now.", null)
    }

    private fun receiveRecoveryInput(engine: Any, method: String, arguments: Any?,
        reply: (Map<String, Any?>) -> Unit) {
        val request = RecoveryInputRequest.parse(method, arguments)
        if (request == null) { reply(emptyMap()); return }
        fun failed(code: VaultFailureCode) = reply(request.reply("failed", mapOf("code" to
            if (code in setOf(VaultFailureCode.BUSY, VaultFailureCode.INACTIVE, VaultFailureCode.CANCELLED,
                VaultFailureCode.EXPIRED, VaultFailureCode.DENIED, VaultFailureCode.UNAVAILABLE))
                vaultChannelCode(code) else "vault_storage")))
        val parent = setupFlow
        val owner = recoveryOwner
        val scope = setupScope
        if (parent == null || owner == null || scope == null || parent.id != request.id ||
            parent.generation != request.generation) {
            if (method == "recoveryInput.cancel") reply(request.reply("absent"))
            else failed(VaultFailureCode.CANCELLED)
            return
        }
        val frame = parent.snapshot()
        if (frame["phase"] != SetupBackupPhase.RESTORE_INPUT.wire || frame["revision"] != request.revision ||
            parent.isTerminal || credentialFlutterEngine !== engine || nativeScope !== scope || !scope.owner.isCurrent) {
            failed(VaultFailureCode.CANCELLED); return
        }
        try {
            if (method == "recoveryInput.cancel") {
                reply(request.reply(if (owner.cancelInput(request.operation)) "closed" else "absent"))
                return
            }
            if (recoveryCustodyFault()) throw VaultFailure(VaultFailureCode.STORAGE)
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
            val owner = setupFlow?.takeIf { it.matches(request) }
            val receipt = setupReceipt?.takeIf { it["id"] == request.id && it["generation"] == request.generation }
            try {
                when (command) {
                    "readSetupFlow" -> result.success(owner?.snapshot() ?: receipt ?: SetupFlowRequest.absent(request))
                    "awaitSetupTermination" -> if (owner != null) owner.awaitTermination(request, result::success)
                        else result.success(receipt ?: SetupFlowRequest.absent(request))
                    "awaitSetupCompletion" -> when {
                        owner != null -> owner.awaitCompletion(request, result::success)
                        receipt == null -> result.success(SetupFlowRequest.absent(request))
                        !setupReceiptCanAwaitCompletion -> throw VaultFailure(VaultFailureCode.CANCELLED)
                        request.revision == receipt["revision"] || request.revision == setupReceiptSavingRevision -> result.success(receipt)
                        else -> throw VaultFailure(VaultFailureCode.CANCELLED)
                    }
                    "cancelSetupFlow" -> if (owner != null) owner.cancel(VaultFailureCode.CANCELLED, result::success)
                        else result.success(receipt ?: SetupFlowRequest.absent(request))
                    "continueSetupFlow" -> {
                        if (!isForeground) throw VaultFailure(VaultFailureCode.INACTIVE)
                        val parent = owner ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                        if (parent.displaySuspended && request.action != "resumeDisplay") throw VaultFailure(VaultFailureCode.INACTIVE)
                        val scope = setupScope?.takeIf { nativeScope === it && it.owner.isCurrent }
                            ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                        if (request.action == "resumeDisplay") {
                            if (wordDisplay?.isTerminal == false || wordDisplay?.cleanupUncertain == true ||
                                parent.quizAdvancePending || recoveryCustodyFault() || !screenIsInteractive() || !nativeWindowFocused)
                                throw VaultFailure(VaultFailureCode.INACTIVE)
                            parent.continueFlow(request, result::success)
                            return
                        }
                        val admission = result as? CredentialOperationAdmission ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                        parent.continueFlow(request, result::success, admitted = {
                            scope.credential = admission.admit(
                                { setupFlow === parent && nativeScope === scope && scope.owner.isCurrent },
                                { if (setupFlow === parent) parent.cancel(VaultFailureCode.CANCELLED) })
                        })
                    }
                }
            } catch (error: Exception) { setupCallFailure(result, error) }
            return
        }
        when {
            !isForeground -> { setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE)); return }
            recoveryCustodyFault() -> { setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE)); return }
            setupBeginPending || setupFlow != null || recoveryCustodyBusy() -> {
                setupCallFailure(result, VaultFailure(VaultFailureCode.BUSY)); return
            }
        }
        setupBeginPending = true
        val engine = credentialFlutterEngine
        val ticket = rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        probeExecutor.execute {
            val inventory = runCatching { inspectNativeInventory() }
            runOnUiThread {
                setupBeginPending = false
                when {
                    recoveryCustodyFault() -> setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE))
                    credentialFlutterEngine !== engine -> setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE))
                    !isForeground || !rustAdmission.isCurrent(ticket) || storageTicket == null ||
                        !AndroidVaultStorageGate.process.isObservationCurrent(storageTicket) ->
                        setupCallFailure(result, VaultFailure(VaultFailureCode.INACTIVE))
                    setupFlow != null || recoveryCustodyBusy() -> setupCallFailure(result, VaultFailure(VaultFailureCode.BUSY))
                    inventory.getOrNull()?.state !in setOf(VaultInventoryState.EMPTY, VaultInventoryState.LOCKED) ->
                        setupCallFailure(result, VaultFailure(VaultFailureCode.STORAGE))
                    else -> admitSetupFlow(request, result)
                }
            }
        }
    }

    private fun recordSetupCompletion(mode: AndroidRecoverySession.Mode) {
        val ticket = captureSecurityLogTicket() ?: return
        if (!ticket.hidden) WalletSecurityLog.forApp(this).record(ticket,
            if (mode == AndroidRecoverySession.Mode.CREATE) SecurityEventKind.CREATED else SecurityEventKind.RESTORED) {
            securityLogWorkerCurrent(ticket)
        }
    }

    private fun installSetupWordDisplay(snapshot: Map<String, Any>, scope: NativeScope,
        overlay: AndroidRecoveryOwner, parent: SetupFlowOwner) {
        if (wordDisplay?.isTerminal == false) throw VaultFailure(VaultFailureCode.BUSY)
        val engine = credentialFlutterEngine ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        val quiz = snapshot["phase"] == SetupBackupPhase.QUIZ_READY.wire
        val request = WordDisplayRequest(parent.id, parent.generation, snapshot["revision"] as Long,
            if (quiz) snapshot["round"] as Int else null)
        lateinit var display: WordDisplayOwner
        display = WordDisplayOwner(privateWorkEffects, request, engine,
            admission = {
                val current = parent.snapshot()
                when {
                    setupFlow !== parent || setupScope !== scope || nativeScope !== scope || !scope.owner.isCurrent ||
                        wordDisplay !== display || parent.isTerminal || current["phase"] != (if (quiz) "quizReady" else "wordsReady") ||
                        current["revision"] != request.revision -> WordDisplayFailure.STALE_READ
                    recoveryCustodyFault() -> WordDisplayFailure.CLEANUP_UNCERTAIN
                    !wordDisplaySafe(engine) -> WordDisplayFailure.INACTIVE
                    else -> null
                }
            }, read = { reply ->
                parent.displayReadStarted(request)
                if (quiz) idlePreferences.beginSecret(parent)
                if (!quiz) idlePreferences.beginSecret(display)
                reply(runCatching { if (quiz) overlay.consumePublicQuiz(request) else overlay.consumePublicWords(request) }
                    .onFailure { if (quiz) parent.recordQuizFailure((it as? VaultFailure)?.code) })
            },
            closeNative = { reason, done ->
                if (reason == WordDisplayEnd.SUSPENDED) {
                    parent.suspendDisplay()
                    val clean = runCatching(overlay::suspendDisplay).isSuccess
                    idlePreferences.endSecret(display)
                    idlePreferences.endSecret(parent)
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
                if (!erased) recoveryFault = true
                if (parent.quizProtected && !erased) {
                    parent.recordQuizCleanup(WordDisplayEnd.INTERRUPTED, false)
                    idlePreferences.endSecret(display)
                    done(false)
                    parent.cancel(VaultFailureCode.STORAGE)
                    return@WordDisplayOwner
                }
                if (reason == WordDisplayEnd.CONTINUED && erased) {
                    idlePreferences.endSecret(display)
                    done(true)
                }
                else parent.cancel(if (reason == WordDisplayEnd.EXPIRED) VaultFailureCode.EXPIRED
                    else if (reason == WordDisplayEnd.CANCELLED) VaultFailureCode.CANCELLED
                    else VaultFailureCode.RECOVERY_INTERRUPTED) {
                    idlePreferences.endSecret(display)
                    done(erased && !recoveryFault && !nativeVault.hasCleanupFault && it["code"] != "vault_storage")
                }
            }, settled = ::wordBorrowSettled)
        wordDisplay = display
        if (quiz) display.receive(engine, request, false) { ended ->
            if (ended is WordDisplayReply.Failed) parent.cancel(VaultFailureCode.RECOVERY_INTERRUPTED)
        }
    }

    private fun receiveSetupDisplay(engine: Any, method: String, request: WordDisplayRequest,
        reply: (WordDisplayReply) -> Unit) {
        val identity = request.copy(slot = null)
        fun reject(code: WordDisplayFailure) = reply(WordDisplayReply.Failed(identity, code))
        val parent = setupFlow
        val scope = setupScope
        val overlay = recoveryOwner
        if (parent == null || scope == null || overlay == null || request.id != parent.id || request.generation != parent.generation) {
            reject(WordDisplayFailure.STALE_READ); return
        }
        parent.displayFailure(identity)?.let { reject(it); return }
        if (nativeScope !== scope || !scope.owner.isCurrent || recoveryCustodyFault()) {
            reject(WordDisplayFailure.CLEANUP_UNCERTAIN); return
        }
        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
        if (parent.quizAdvancePending) { reject(WordDisplayFailure.BUSY); return }
        val display = wordDisplay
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
                idlePreferences.beginSecret(parent)
                display.close(WordDisplayEnd.CONTINUED) { clean ->
                    if (clean && setupFlow === parent && !parent.isTerminal) parent.wordsReleased(identity)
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
                        if (setupFlow !== parent) { reject(WordDisplayFailure.STALE_READ); return }
                        parent.displayFailure(identity)?.let { reject(it); return }
                        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
                        if (!first) overlay.advancePublicQuiz()
                        // Public publication can synchronously install the global cover and
                        // retire this parent. Never deliver or install its successor after that.
                        if (setupFlow !== parent || parent.isTerminal || nativeScope !== scope ||
                            !scope.owner.isCurrent) {
                            reject(WordDisplayFailure.STALE_READ); return
                        }
                        if (!wordDisplaySafe(engine)) { reject(WordDisplayFailure.INACTIVE); return }
                        val snapshot = parent.snapshot()
                        if (snapshot["phase"] == SetupBackupPhase.QUIZ_READY.wire) {
                            installSetupWordDisplay(snapshot, scope, overlay, parent)
                            val successor = checkNotNull(wordDisplay)
                            successor.receive(engine, successor.request, true, reply)
                        } else {
                            check(snapshot["phase"] in setOf(SetupBackupPhase.CONFIRMED.wire, SetupBackupPhase.EXHAUSTED.wire))
                            idlePreferences.endSecret(parent)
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
            !isForeground -> { completion(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))); return }
            custodyFault -> { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
            custodyBusy -> { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        }
        val engine = credentialFlutterEngine
        if (admission == null || engine == null) {
            completion(Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE))); return
        }
        val scope = try { reserveScope(ScopeKind.PHRASE, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        val child = try { admission.admit(
            { nativeScope === scope && scope.owner.isCurrent && credentialFlutterEngine === engine },
            { if (nativeScope === scope) wordDisplay?.interrupt() })
        } catch (failure: Exception) { finishScope(scope, true) { completion(Result.failure(failure)) }; return }
        scope.credential = child
        scope.committed = true
        val request = WordDisplayRequest(id)
        val securityLogTicket = captureSecurityLogTicket()
        var authorized = false
        lateinit var display: WordDisplayOwner
        display = WordDisplayOwner(privateWorkEffects, request, engine,
            admission = {
                when {
                    nativeScope !== scope || !scope.owner.isCurrent || wordDisplay !== display -> WordDisplayFailure.STALE_READ
                    !authorized -> WordDisplayFailure.DENIED
                    custodyFault -> WordDisplayFailure.CLEANUP_UNCERTAIN
                    !wordDisplaySafe(engine) -> WordDisplayFailure.INACTIVE
                    else -> null
                }
            },
            read = { reply ->
                idlePreferences.beginSecret(display)
                nativeVault.consumePhrase(id) { result ->
                    reply(result.mapCatching { packet ->
                        val words = AndroidPhraseWords(checkNotNull(packet))
                        WordDisplayReply.Words(request, phraseDictionary, words::wordIndex, words::close,
                            published = {
                                securityLogTicket?.let { ticket ->
                                    WalletSecurityLog.forApp(this).record(ticket, SecurityEventKind.PHRASE_VIEWED) {
                                        securityLogWorkerCurrent(ticket)
                                    }
                                }
                            })
                    })
                }
            },
            closeNative = { _, done ->
                if (wordDisplay === display) phraseAuthorizationReady = null
                nativeVault.closePhrase(id) { cleanup ->
                    val clean = cleanup.isSuccess && !custodyFault
                    if (!clean) phraseFault = true
                    finishScope(scope, clean) { idlePreferences.endSecret(display); done(clean) }
                }
            }, settled = ::wordBorrowSettled)
        wordDisplay = display
        phraseStarting = true
        try {
            nativeVault.revealPhrase(id, android.os.SystemClock.elapsedRealtime() + 120_000,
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
        } finally { phraseStarting = false }
    }

    private val phraseDictionary by lazy { consumeRecoveryDictionary(NativeBridge.vaultDictionary()) }
    private fun wordDisplaySafe(engine: Any) = credentialFlutterEngine === engine && isForeground && nativeWindowFocused &&
        screenIsInteractive() && !isDestroyed && !isFinishing && window.decorView.isAttachedToWindow && !appPrivacyCover.held
    private fun awaitPhrasePrivacy(engine: Any, display: WordDisplayOwner, publish: () -> Unit) {
        if (credentialFlutterEngine !== engine || wordDisplay !== display || display.isTerminal)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        // The coordinator keeps its original grant, selected owner, deadline and timer.
        phraseAuthorizationReady = {
            if (wordDisplay === display && !display.isTerminal && !custodyFault && wordDisplaySafe(engine)) {
                phraseAuthorizationReady = null
                val root = nativeScope?.takeIf { it.kind == ScopeKind.PHRASE && it.id == display.request.id }?.owner
                if (root?.privateWork?.phase(PrivateWorkPhase.PRIVATE) == true) publish()
            }
        }
        phraseAuthorizationReady?.invoke()
    }
    private fun wordBorrowSettled(clean: Boolean) {
        if (!clean) appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
        appPrivacyCover.wordBorrowSettled()
    }
    private fun wordDisplayEnd(error: Throwable?): WordDisplayEnd = when ((error as? VaultFailure)?.code) {
        VaultFailureCode.EXPIRED -> WordDisplayEnd.EXPIRED
        VaultFailureCode.CANCELLED -> WordDisplayEnd.CANCELLED
        else -> WordDisplayEnd.INTERRUPTED
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        AppAppearance.applyWindowBackground(this)
        findViewById<ViewGroup>(android.R.id.content)?.let(::refreshNativeAppearanceTree)
    }

    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        pendingSetupInterruption = lastNonConfigurationInstance as? RecoverySetupInterruption
        val reporter = java.lang.ref.WeakReference(this)
        ClearedFailureReports.listener = { reporter.get()?.flushClearedFailures() }
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT >= 31) {
            window.setHideOverlayWindows(true)
        }
        window.decorView.filterTouchesWhenObscured = true
        window.decorView.importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        window.decorView.importantForContentCapture = android.view.View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        AppAppearance.applyWindowBackground(this)
        super.onCreate(savedInstanceState)
        appPrivacyCover.ensureProtected()
        launchDrawHold = LaunchDrawHold(window.decorView) {
            launchInventoryObserved && !appPrivacyCover.held || custodyFault
        }
        ContextCompat.registerReceiver(this, screenOffReceiver, IntentFilter(Intent.ACTION_SCREEN_OFF),
            ContextCompat.RECEIVER_NOT_EXPORTED)
        screenOffReceiverRegistered = true
        autoLockOwner = AndroidAutoLock.process(this, sessionSelection).also { owner ->
            owner.attach(this) {
                // A foreground retry may already have drained this exact fence.
                if (sessionSelection.isDraining()) lockWalletForLifecycle()
                walletFlow?.close()
            }
            runCatching { AndroidAutoLock.read(presentationStore) }.onFailure { owner.lockImmediately() }
        }
        // The root journal is reconciled only after a fresh authenticated root read.
        // Never inspect or adopt the former single-seed namespace.
    }

    // FlutterActivity is not an AndroidX dispatcher owner: API 31/32 still use
    // this ingress. API 33+ overlays register and retire priority Back callbacks.
    // GestureBackNavDetector flags this legacy override without checking that split.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (dismissImeForSystemBack()) return
        if (setupFlow?.isSaving == true) return
        super.onBackPressed()
    }

    private fun dismissImeForSystemBack(): Boolean {
        if (window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true) return false
        // Overlay-priority callbacks precede the IME. Keep the current input
        // owner intact until a later Back arrives with the keyboard hidden.
        window.insetsController?.hide(android.view.WindowInsets.Type.ime())
        return true
    }

    private fun handleNetworkChannelCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ): Boolean {
        if (call.method != "networkSwitch") return false
        val args = call.arguments as? Map<*, *>
        val target = (args?.get("target") as? Int)?.let { runCatching { VaultNetwork.fromWire(it) }.getOrNull() }
        val session = PresentationRequest.session(args, setOf("version", "target", "session"))
            ?.let(PresentationRequest::sessionBytes)
        if (target == null || session == null || target == VaultNetwork.selected()) {
            session?.fill(0)
            result.error("invalid_argument", "Invalid network selection.", null)
        } else {
            switchNetwork(target, session, result)
        }
        return true
    }

    private var homePresentationEffects: HomePresentationEffects? = null
    private var appAppearanceChannel: AppAppearanceChannel? = null
    private var keyboardFrame: KeyboardFrame? = null
    private var credentialFlutterEngine: FlutterEngine? = null
    private var credentialOperations: CredentialOperationRegistry? = null
    private var credentialOperationChannel: CredentialOperationChannel? = null
    private var launchDrawHold: LaunchDrawHold? = null
    private var launchInventoryObserved = false
    private var nativeWindowFocused = true
    private var transientWordCover = false
    private fun protectTransientOsCover() {
        val prior = transientWordCover
        transientWordCover = screenIsInteractive()
        try { appPrivacyCover.protectForOsTransition() }
        finally { transientWordCover = prior }
    }
    private val appPrivacyCover by lazy {
        AppPrivacyCover(this, { isForeground && nativeWindowFocused && screenIsInteractive() }, {
            setupFlow?.quizDisplayActive != true && wordDisplay?.borrowed != true && wordDisplay?.cleanupUncertain != true
        }, { null },
            {
                val parent = setupFlow
                if (transientWordCover && parent != null && !parent.isTerminal) {
                    parent.suspendDisplay()
                    recoveryOwner?.suspendDisplay()
                    idlePreferences.endSecret(parent)
                    val display = wordDisplay
                    if (display?.request?.setup == true) display.close(WordDisplayEnd.SUSPENDED)
                    else display?.takeIf { it.borrowed }?.interrupt()
                } else {
                    if (parent?.quizProtected == true) interruptSetupFlow()
                    wordDisplay?.takeIf { it.borrowed }?.interrupt()
                }
            }, { setupFlow?.quizDisplayActive == true || wordDisplay?.borrowed == true },
            { launchDrawHold?.close() },
            driver = privacyTransitionDriver,
            faulted = { custodyFault })
    }

    private fun readyAppPrivacy(engine: Any, tuple: AppPrivacyTuple): CredentialOperationReply {
        // Word/native cleanup may fail after its credential child already settled.
        // Recheck the native fault before accepting any later public-frame proof.
        if (custodyFault) appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
        val wasHeld = appPrivacyCover.held
        val reply = appPrivacyCover.ready(engine, tuple)
        if (reply is CredentialOperationReply.Privacy && reply.status == AppPrivacyReadyStatus.RELEASED) {
            accountHandler.post { if (credentialFlutterEngine === engine) phraseAuthorizationReady?.invoke() }
            // Torch state is not published while covered; report it once the preview returns.
            if (wasHeld) accountHandler.post { currentCapture?.republishTorch() }
        }
        return reply
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        credentialFlutterEngine?.let(::retireCredentialEngine)
        super.configureFlutterEngine(flutterEngine)
        credentialFlutterEngine = flutterEngine
        lateinit var operationTransport: CredentialOperationChannel
        val registry = CredentialOperationRegistry(
            workEffects = privateWorkEffects,
            safe = { credentialFlutterEngine === flutterEngine && isForeground && screenIsInteractive() && !isDestroyed && !isFinishing },
            protect = { if (credentialFlutterEngine === flutterEngine) appPrivacyCover.protectForOsTransition() },
            revoked = { operation, reason ->
                if (credentialFlutterEngine === flutterEngine) operationTransport.operationRevoked(operation, reason)
            },
            attachPrivacy = { reply -> appPrivacyCover.attach(flutterEngine, reply) },
            readyPrivacy = { readyAppPrivacy(flutterEngine, it) },
        )
        credentialOperations = registry
        operationTransport = CredentialOperationChannel(flutterEngine.dartExecutor.binaryMessenger, registry,
            publishSessionState = ::publishSessionState,
            sessionDeliveryFailed = { if (credentialOperationChannel === operationTransport) sessionDeliveryDidFail() },
            wordInterrupted = {
                extraWordInput?.close()
                if (recoveryOwner?.restoreInputActive == true) interruptSetupFlow()
                wordDisplay?.takeIf { !it.isTerminal }?.let {
                    appPrivacyCover.protectForOsTransition()
                    it.interrupt()
                }
            }, secretInput = { method, arguments, reply ->
                if (method.startsWith("extraWord.")) receiveExtraWordInput(method, arguments, reply)
                else receiveRecoveryInput(flutterEngine, method, arguments, reply)
            }) { method, request, reply ->
            if (method == "wordDisplay.setup.advance" || method == "quizDisplay.setup.choose")
                receiveSetupDisplay(flutterEngine, method, request, reply)
            else {
                val owner = wordDisplay
                if (request.setup && setupFlow?.snapshot()?.get("phase") == SetupBackupPhase.QUIZ_READY.wire)
                    reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ))
                else if (owner == null) reply(WordDisplayReply.Failed(request, WordDisplayFailure.STALE_READ))
                else owner.receive(flutterEngine, request, method.endsWith(".consume"), reply)
            }
        }
        credentialOperationChannel = operationTransport
        appPrivacyCover.bind(flutterEngine) { tuple ->
            if (credentialFlutterEngine === flutterEngine) operationTransport.privacyCover(tuple)
        }
        homePresentationEffects?.dispose()
        homePresentationEffects = HomePresentationEffects(this, flutterEngine.dartExecutor.binaryMessenger)
        appAppearanceChannel?.dispose()
        appAppearanceChannel = AppAppearanceChannel(this, flutterEngine.dartExecutor.binaryMessenger) {
            AppAppearance.applyWindowBackground(this)
            findViewById<ViewGroup>(android.R.id.content)?.let(::refreshNativeAppearanceTree)
        }
        keyboardFrame?.dispose()
        keyboardFrame = KeyboardFrame(this, flutterEngine.dartExecutor.binaryMessenger)
        oneTimeVerification.bootstrap()
        MethodChannel(CredentialWorkMessenger(flutterEngine.dartExecutor.binaryMessenger, registry::transportFailed), CHANNEL_NAME)
            .also { accountChannel = it }
            .setMethodCallHandler { incoming, originalResult ->
                if (credentialFlutterEngine !== flutterEngine) {
                    originalResult.error("vault_inactive", "The host engine changed.", null)
                    return@setMethodCallHandler
                }
                if (custodyFault) sessionPresentationDriver.snapshot(true)
                val metadata = runCatching { sessionContextMetadata(incoming.method, incoming.arguments) }.getOrNull()
                val admitted = if (metadata == null) null else sessionPresentationDriver.check(1, metadata)
                if (metadata != null && admitted == null) sessionDeliveryDidFail()
                if (admitted == null || admitted.status != 0) {
                    if (admitted?.status == 9) sessionDeliveryDidFail()
                    val published = publishSessionState()
                    originalResult.error(if (published) "vault_cancelled" else "vault_storage", "Wallet context changed.", null)
                    return@setMethodCallHandler
                }
                val contextual = admitted.required
                val contextArguments = incoming.arguments as? Map<*, *>
                val incoming = if (contextual) MethodCall(incoming.method, contextArguments!! - setOf("contextKind", "contextGeneration")) else incoming
                fun observeContext(reply: MethodChannel.Result): MethodChannel.Result = object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        if (credentialFlutterEngine !== flutterEngine) {
                            reply.error("vault_inactive", "The host engine changed.", null); return
                        }
                        val checked = if (contextual) runCatching { sessionPresentationDriver.check(2,
                            sessionContextMetadata(incoming.method, contextArguments, value)) }.getOrNull() else admitted
                        if (contextual && (checked == null || checked.status == 9)) sessionDeliveryDidFail()
                        if (contextual && (checked == null || checked != admitted)) {
                            error("vault_context_changed", "Wallet context changed.", null); return
                        }
                        if (!publishSessionState()) { reply.error("vault_storage", "Session state is unavailable.", null); return }
                        reply.success(if (contextual && value is Map<*, *>) value + ("context" to admitted.fields) else value)
                    }
                    override fun error(code: String, message: String?, details: Any?) {
                        if (credentialFlutterEngine !== flutterEngine) {
                            reply.error("vault_inactive", "The host engine changed.", null); return
                        }
                        if (publishSessionState()) reply.error(code, message, details)
                        else reply.error("vault_storage", "Session state is unavailable.", null)
                    }
                    override fun notImplemented() {
                        if (credentialFlutterEngine === flutterEngine) publishSessionState()
                        reply.notImplemented()
                    }
                }
                val operation = (incoming.arguments as? Map<*, *>)?.get("operation")
                val converted = incoming.method in CredentialWorkMessenger.starts
                if (converted && !CredentialOperationProtocol.operation(operation)) {
                    originalResult.error("invalid_argument", "Invalid credential operation.", null)
                    return@setMethodCallHandler
                }
                val call = if (converted) MethodCall(incoming.method, (incoming.arguments as Map<*, *>) - "operation") else incoming
                val result = if (converted) CredentialOperationAdmission(operation as String, registry, originalResult,
                    selectionSession = { value ->
                        if (call.method == "vaultInspect" && value?.get("status") == "opened" ||
                            call.method == "launchVaultPasscodeChange" && value?.get("status") == "changed")
                            WalletPresentation.read().session else null
                    }, nativeFailure = { code ->
                        if (code in setOf("vault_storage", "vault_custody_missing", "vault_custody_corrupt"))
                            appPrivacyCover.observeInventory(PrivacyInventory.UNAVAILABLE)
                    }, observeCompletion = { observeContext(securityLogObserver.wrap(call, it)) })
                    else observeContext(securityLogObserver.wrap(call, originalResult))
                AndroidAutoLock.checkBeforeAdmission()
                if (autoLockSettings.handle(call, result)) return@setMethodCallHandler
                if (securityLogObserver.handle(call, result)) return@setMethodCallHandler
                if (ConnectionSettings.handle(this, call, result)) return@setMethodCallHandler
                if (call.method == "recommendedToastTimeout") {
                    try {
                        val payload = VaultToastTiming.reply(call.arguments) { duration, flags ->
                            getSystemService(AccessibilityManager::class.java)
                                .getRecommendedTimeoutMillis(duration, flags)
                        }
                        if (payload == null) result.error("invalid_argument", "Invalid toast timing request.", null)
                        else result.success(payload)
                    } catch (_: Exception) {
                        result.error("toast_timing_unavailable", "Toast timing is unavailable.", null)
                    }
                    return@setMethodCallHandler
                }
                if (handleExperimentalSettingCall(call, result)) return@setMethodCallHandler
                if (!experimentalSettingsAdmitStart(oneTimeVerification) &&
                    (call.method.startsWith("start") || call.method in setOf("revealAccount", "revealReceiveAddress",
                        "revealQuantumSafeAddress", "revealQuantumSafeAccount"))) {
                    result.error("vault_busy", "Finish the current step before trying again.", null)
                    return@setMethodCallHandler
                }
                if (handleNetworkChannelCall(call, result)) return@setMethodCallHandler
                if (handleWalletAvatar(call, result)) return@setMethodCallHandler
                if (call.method == "readVaultUnlockSettings") {
                    if (call.arguments != null || !isForeground || custodyUnavailable) {
                        result.error("vault_busy", "Unlock settings are unavailable now.", null)
                    } else try {
                        readSelectedCredentialBinding().use { binding ->
                            val biometricEnabled = AndroidVaultBiometrics.configuredForSettings(this, binding.walletId)
                            readSelectedCredentialBinding().use { current ->
                                check(current.method == binding.method && current.walletId.contentEquals(binding.walletId))
                            }
                            result.success(mapOf(
                                "version" to 1,
                                "method" to if (binding.method == WalletCredentialMethod.PIN) "pin" else "password",
                                "biometricName" to AndroidVaultBiometrics.displayName(this),
                                "biometricEnabled" to biometricEnabled,
                                "biometricAvailable" to AndroidVaultBiometrics.isAvailable(this),
                            ))
                        }
                    } catch (_: Exception) {
                        result.error("vault_unavailable", "The selected vault is unavailable.", null)
                    }
                    return@setMethodCallHandler
                }
                if (call.method == "readVaultSigningSettings") {
                    if (call.arguments != null || !isForeground || custodyUnavailable) {
                        result.error("vault_busy", "Signing settings are unavailable now.", null)
                    } else try {
                        readSelectedCredentialBinding().use { binding ->
                            val settings = AndroidVaultBiometrics.signingSettings(this, binding.walletId)
                            readSelectedCredentialBinding().use { current ->
                                if (current.method != binding.method || !current.walletId.contentEquals(binding.walletId))
                                    throw VaultFailure(VaultFailureCode.CANCELLED)
                            }
                            result.success(mapOf(
                                "version" to 1,
                                "method" to if (binding.method == WalletCredentialMethod.PIN) "pin" else "password",
                                "biometricName" to AndroidVaultBiometrics.displayName(this),
                                "biometricEnabled" to settings.second,
                                "biometricAvailable" to AndroidVaultBiometrics.isAvailable(this),
                                "policy" to settings.first.channelValue,
                            ))
                        }
                    } catch (_: Exception) {
                        result.error("vault_storage", "Signing settings could not be read.", null)
                    }
                    return@setMethodCallHandler
                }
                if (call.method == "configureVaultSigningSettings") {
                    val policy = WalletSigningPolicy.fromRequest(call.arguments)
                    if (policy == null) result.error("invalid_argument", "Invalid signing settings.", null)
                    else configureVaultBiometrics(result, signingPolicy = policy)
                    return@setMethodCallHandler
                }
                if (call.method == "configureVaultBiometrics") {
                    if (call.arguments != emptyMap<String, Any?>() && call.arguments != mapOf("version" to 1)) {
                        result.error("invalid_argument", "Biometric configuration takes no arguments.", null)
                    } else configureVaultBiometrics(result)
                    return@setMethodCallHandler
                }
                if (call.method == "appVersion") {
                    if (call.arguments != null) result.error("invalid_argument", "App version takes no arguments.", null)
                    else {
                        val metadata = try {
                            val info = if (Build.VERSION.SDK_INT >= 33)
                                packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                            else packageManager.getPackageInfo(packageName, 0)
                            appVersionMetadataPayload(info.versionName, info.longVersionCode,
                                NativeBridge.supportedNetworkUpgradeName())
                        } catch (_: Exception) { appVersionMetadataPayload(null, null, null) }
                        result.success(metadata)
                    }
                    return@setMethodCallHandler
                }
                if (call.method == "openApplicationSettings") {
                    openApplicationSettings(this, call.arguments, result)
                    return@setMethodCallHandler
                }
                if (handleScanPresentationCall(call, result)) return@setMethodCallHandler
                if (frozenPreview.hasOwner && call.method == "finishSharedSpend") {
                    result.error("vault_busy", "Finish the current step first.", null)
                    return@setMethodCallHandler
                }
                if (handleUnifiedCall(call, result)) return@setMethodCallHandler
                if (handleRoundCall(call, result)) return@setMethodCallHandler
                if (handleAddressCloseCall(call, result)) return@setMethodCallHandler
                when (call.method) {
                    "launchVaultRetirement" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid wallet removal request.", null)
                        else presentRetirement(id, result as? CredentialOperationAdmission) { outcome -> outcome.fold(
                            { status ->
                                if (status == VaultRetirementOutcome.REMOVED) {
                                    qrPresentation.revokeAll()
                                    accountDisplayId = null
                                    // Removal clears one encrypted slot; global settings and root stay.
                                }
                                result.success(mapOf("version" to 1, "id" to id, "status" to status.name.lowercase(java.util.Locale.ROOT)))
                            },
                            { failure -> result.error("vault_${((failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE).name.lowercase(java.util.Locale.ROOT)}", "Wallet removal did not complete.", null) },
                        ) }
                    }
                    "cancelVaultRetirement" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid wallet removal cancellation.", null)
                        else if(walletFlowId==id&&walletFlowKind==5&&walletFlow!=null)walletFlow!!.close{cleanup->
                            if(cleanup.isSuccess)result.success(mapOf("version" to 1,"id" to id,"status" to "cancelled"))
                            else result.error("vault_storage","Wallet removal closure was not confirmed.",null)
                        }
                        else result.success(mapOf("version" to 1, "id" to id, "status" to "absent"))
                    }
                    "startVaultAddressScan" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        when {
                            id == null -> result.error("invalid_argument", "Invalid address scan.", null)
                            !isForeground -> result.error("vault_inactive", "Address scan is unavailable now.", null)
                            custodyFault -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            custodyBusy || cameraAdmissions.hasOwner -> result.error("vault_busy", "Address scan is unavailable now.", null)
                            ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                                result.error("vault_camera_permission", "Camera permission is required.", null)
                            else -> startAddressScan(id, result)
                        }
                    }
                    "verifyVaultAddress" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid address verification.", null)
                        else if (unifiedScans.passiveSelection(id)) result.error("vault_busy", "Finish opening this address check first.", null)
                        else if (!retireDirectCapture(id)) result.error("vault_storage", "Camera closure was not confirmed.", null)
                        else addressScans.verify(id) { completion -> completion.fold(
                            { verification -> result.success(mapOf("version" to 2, "id" to id, "verification" to verification)) },
                            { failure -> result.error("vault_${((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT)}", "Address verification did not complete.", null) },
                        ) }
                    }
                    "sharedSpendResponseFrame" -> {
                        val source = call.arguments as? Map<*, *>
                        val id = source?.takeIf { it.keys == setOf("version", "id", "displayId", "index") }
                            ?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
                        val displayId = source?.get("displayId") as? String
                        val index = source?.get("index") as? Int
                        if (id != null && displayId != null && index != null && CameraFramePolicy.isValidHandle(displayId) &&
                            sharedSpends.ownsRound(id)) {
                            val scope = nativeScope?.takeIf {
                                it.kind == ScopeKind.SHARED_SPEND && it.id == id && it.owner.isCurrent
                            }
                            if (scope == null) {
                                result.error("vault_cancelled", "The response owner is unavailable.", null)
                                return@setMethodCallHandler
                            }
                            val use = try { scope.owner.acquireUse() } catch (_: Exception) {
                                result.error("vault_cancelled", "The response owner is unavailable.", null)
                                return@setMethodCallHandler
                            }
                            sharedSpends.roundResponseFrame(id, displayId, index, use, {
                                nativeScope === scope && scope.kind == ScopeKind.SHARED_SPEND &&
                                    scope.id == id && scope.owner.isCurrent
                            }) { reply -> deliverRoundResponseFrame(id, displayId, reply, result) }
                            return@setMethodCallHandler
                        }
                        result.error("invalid_argument", "Invalid response frame.", null)
                    }
                    "revealAccount", "revealReceiveAddress", "revealQuantumSafeAddress", "revealQuantumSafeAccount" -> {
                        val id = AccountReveal.parse(call.arguments)
                        when {
                            id == null -> result.error("invalid_argument", "Invalid account reveal.", null)
                            !isForeground -> result.error("vault_inactive", "Account reveal is unavailable now.", null)
                            custodyFault -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            custodyBusy -> result.error("vault_busy", "Account reveal is unavailable now.", null)
                            else -> revealAccount(id, result) { completion ->
                                when (call.method) {
                                    "revealAccount" ->
                                        nativeVault.exportAccount(id, AndroidAccountExportKind.ACCOUNT, completion)
                                    "revealReceiveAddress" ->
                                        nativeVault.exportAccount(id, AndroidAccountExportKind.RECEIVE_ADDRESS, completion)
                                    // Same owner, id and concealment; a fresh protected read.
                                    "revealQuantumSafeAddress" -> nativeVault.revealPqReceiveAddress(id, completion)
                                    else -> nativeVault.revealPqAccountQr(id, completion)
                                }
                            }
                        }
                    }
                    "cancelAccountReveal" -> {
                        val id = AccountReveal.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid account cancellation.", null)
                        else if (accountDisplayId == id) {
                            accountObservation?.close()
                            qrPresentation.revoke(id)
                            accountDisplayId = null
                            appPrivacyCover.reconsiderSafety()
                            finishScope(ScopeKind.ACCOUNT, id, true) { result.success(mapOf("version" to 1, "status" to "closed")) }
                        } else if (accountRevealId != id) result.success(mapOf("version" to 1, "status" to "absent"))
                        else {
                            accountObservation?.close()
                            accountRevealId = null
                            nativeVault.cancel { cleanup ->
                                finishScope(ScopeKind.ACCOUNT, id, cleanup.isSuccess) {
                                    if (cleanup.isFailure) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                                    else result.success(mapOf("version" to 1, "status" to "closed"))
                                }
                            }
                        }
                    }
                    "readAccountReveal" -> {
                        val id = AccountReveal.parse(call.arguments)
                        val owner = accountObservation
                        if (id == null) result.error("invalid_argument", null, null)
                        else if (owner?.id != id || !isForeground || !screenIsInteractive())
                            result.error("vault_cancelled", null, null)
                        else try {
                            val value = checkNotNull(owner).read(credentialFlutterEngine)
                            try { result.success(value) } finally { CredentialOperationProtocol.erase(value) }
                        } catch (failure: Exception) {
                            result.error(vaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null)
                        }
                    }
                    "launchPhraseView" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid phrase viewing request.", null)
                        else presentPhrase(id, result as? CredentialOperationAdmission) { outcome -> deliverPhraseViewResult(id, outcome, result) }
                    }
                    "cancelPhraseView" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        val owner = wordDisplay?.takeIf { !it.request.setup && it.request.id == id && !it.isTerminal }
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
                        } else if (!isForeground) {
                            result.error("vault_inactive", "Vault closure is unavailable now.", null)
                        } else {
                            fun closeSelected() {
                                val scope = try { reserveScope(ScopeKind.PASSPHRASE, checkNotNull(id)) }
                                catch (error: Exception) {
                                    result.error(
                                        vaultChannelCode(AndroidVaultStore.failureCode(error)),
                                        "Vault closure is unavailable now.",
                                        null,
                                    )
                                    return
                                }
                                scope.committed = true
                                nativeVault.closePassphraseContext(SystemClock.elapsedRealtime() + 120_000) { outcome ->
                                    val failure = outcome.exceptionOrNull() as? VaultFailure
                                    finishScope(scope, outcome.isSuccess && !nativeVault.hasCleanupFault) {
                                        if (outcome.isFailure) result.error(
                                            vaultChannelCode(failure?.code ?: VaultFailureCode.NATIVE),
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
                            val overlay = extraWordInput?.takeIf { it.hasWork }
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
                    "networkState" -> {
                        if (call.arguments != null) result.error("invalid_argument", "Network inspection takes no arguments.", null)
                        else try { result.success(runtimeNetworkState()) }
                        catch (_: Exception) { result.error("vault_native", "Network could not be checked.", null) }
                    }
                    "selectedWalletDisplayIdentity" -> {
                        val request = PresentationRequest.displayIdentity(call.arguments)
                        if (!isForeground || request == null) {
                            result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                        } else try {
                            val (shortId, avatar, name) = WalletPresentation.selectedDisplayIdentity(request.first, request.second)
                            result.success(mapOf("version" to 2, "shortId" to shortId, "avatar" to avatar, "name" to name))
                        } catch (_: Exception) {
                            result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                        } finally { request.first.fill(0) }
                    }
                    "selectedWalletSummary" -> {
                        val session = PresentationRequest.session(
                            call.arguments, setOf("version", "session"),
                        )?.let(PresentationRequest::sessionBytes)
                        if (!isForeground || session == null) {
                            result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                        } else try {
                            val (number, count) = WalletPresentation.selectedWalletSummary(session)
                            result.success(mapOf("version" to 2, "number" to number, "count" to count))
                        } catch (_: Exception) {
                            result.error("vault_inactive", "Wallet presentation is unavailable now.", null)
                        } finally { session.fill(0) }
                    }
                    "walletSelectionSession" -> {
                        val args = call.arguments as? Map<*, *>
                        if (args == null || args.keys != setOf("version") || args["version"] !is Int || args["version"] != 1) {
                            result.error("invalid_argument", "Invalid wallet selection session request.", null)
                        } else try {
                            result.success(mapOf("version" to 1, "session" to WalletPresentation.selectionSession()))
                        } catch (error: Exception) {
                            result.error(vaultChannelCode(AndroidVaultStore.failureCode(error)), "Wallet selection is unavailable now.", null)
                        }
                    }
                    "vaultPresentationRead" -> {
                        if (!PresentationRequest.slotRead(call.arguments)) result.error("invalid_argument", "Invalid presentation read.", null)
                        else readPresentation(result)
                    }
                    "vaultPresentationWrite" -> {
                        val request = PresentationRequest.slotWrite(call.arguments)
                        if (request == null) result.error("invalid_argument", "Invalid account name.", null)
                        else writePresentation(request.first, request.second, result, request.third)
                    }
                    "beginQrPresentation" -> {
                        val request = PresentationRequest.beginQr(call.arguments)
                        when {
                            request == null -> result.error("invalid_argument", "Invalid QR presentation request.", null)
                            !isForeground -> result.error("vault_inactive", "QR presentation is unavailable now.", null)
                            !qrPresentation.begin(request.first, request.second, accountDisplayId) { id ->
                                id == accountDisplayId || id == sharedDisplayId
                            } -> result.error("vault_unavailable", "QR presentation has no current native owner.", null)
                            else -> result.success(mapOf("version" to 1, "id" to request.first, "status" to "active"))
                        }
                    }
                    "endQrPresentation" -> {
                        val id = PresentationRequest.endQr(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid QR presentation closure.", null)
                        else result.success(mapOf("version" to 1, "id" to id, "status" to if (qrPresentation.end(id)) "ended" else "absent"))
                    }
                    "acknowledgeSetupInterruption" -> {
                        val response = acknowledgeSetupInterruption(call.arguments)
                        if (response == null) result.error("invalid_argument", "Invalid setup interruption acknowledgement.", null)
                        else result.success(response)
                    }
                    "vaultInventory" -> {
                        if (call.arguments != null) result.error("invalid_argument", "Vault inventory takes no arguments.", null)
                        else if (custodyFault) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                        else if (!isForeground || custodyBusy) result.error("vault_busy", "Vault inventory is unavailable now.", null)
                        else {
                            val ticket = rustAdmission.ticket()
                            val storageTicket = AndroidVaultStorageGate.process.observationTicket()
                            probeExecutor.execute {
                                val inventory = inspectNativeInventory()
                                runOnUiThread {
                                    if (custodyFault) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                                    else if (!isForeground || !rustAdmission.isCurrent(ticket) || custodyBusy || storageTicket == null ||
                                        !AndroidVaultStorageGate.process.isObservationCurrent(storageTicket))
                                        result.error("vault_inactive", "Vault inventory was interrupted.", null)
                                    else {
                                        // Feed the verified OS observation before Dart can
                                        // complete cold entry under an unknown privacy fact.
                                        appPrivacyCover.observeInventory(when (inventory.state) {
                                            VaultInventoryState.EMPTY -> PrivacyInventory.EMPTY
                                            VaultInventoryState.LOCKED -> PrivacyInventory.OCCUPIED
                                            else -> PrivacyInventory.UNAVAILABLE
                                        })
                                        if (inventory.state == VaultInventoryState.LOCKED) {
                                            pendingSetupInterruption = null
                                            result.success(inventory.wire())
                                        } else result.success(inventoryWithSetupInterruption(inventory))
                                    }
                                }
                            }
                        }
                    }
                    "vaultCapacityReached" -> {
                        if (call.arguments != null) result.error("invalid_argument", "Vault capacity takes no arguments.", null)
                        else if (custodyFault) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                        else if (!isForeground || custodyBusy) result.error("vault_busy", "Vault capacity is unavailable now.", null)
                        else {
                            val ticket = rustAdmission.ticket()
                            val storageTicket = AndroidVaultStorageGate.process.observationTicket()
                            probeExecutor.execute {
                                val capacity = runCatching { inspectNativeCapacityReached() }
                                runOnUiThread {
                                    if (custodyFault) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                                    else if (!isForeground || !rustAdmission.isCurrent(ticket) || custodyBusy || storageTicket == null ||
                                        !AndroidVaultStorageGate.process.isObservationCurrent(storageTicket))
                                        result.error("vault_inactive", "Vault capacity was interrupted.", null)
                                    else capacity.fold(
                                        onSuccess = { result.success(it) },
                                        onFailure = { result.error("vault_storage", "Vault capacity is unavailable.", null) },
                                    )
                                }
                            }
                        }
                    }
                    "beginWalletAddition" -> {
                        handleBeginWalletAddition(call.arguments, result)
                    }
                    "lockVaultWallet" -> {
                        val painted = PresentationRequest.lockWallet(call.arguments)
                        if (painted == null)
                            result.error("invalid_argument", "Invalid wallet lock request.", null)
                        else if (!isForeground)
                            result.error("vault_busy", "Wallet lock is unavailable now.", null)
                        else if (!registeredLockResources()) {
                            val fault = custodyFault
                            result.error(if (fault) "vault_storage" else "vault_busy",
                                if (fault) "Wallet lock did not complete." else "Wallet lock is unavailable now.", null)
                        }
                        else lockWalletExplicitly(result, painted)
                    }
                    "launchVaultPasscodeChange" -> {
                        val id=VaultReviewScanRequest.parse(call.arguments)
                        if(id==null)result.error("invalid_argument","Invalid passcode change request.",null)
                        else presentWalletAction(3,id, admission = result as? CredentialOperationAdmission){outcome->outcome.fold({result.success(mapOf("version" to 1,"id" to id,"status" to "changed"))},{result.error(vaultChannelCode((it as? VaultFailure)?.code?:VaultFailureCode.NATIVE),"Passcode change did not complete.",null)})}
                    }
                    "cancelVaultPasscodeChange" -> {
                        val id=VaultReviewScanRequest.parse(call.arguments)
                        if(id==null)result.error("invalid_argument","Invalid passcode change cancellation.",null)
                        else if(walletFlowId==id&&walletFlowKind==3&&walletFlow!=null)walletFlow!!.close{outcome->outcome.fold({result.success(mapOf("version" to 1,"id" to id,"status" to "cancelled"))},{result.error("vault_storage","Passcode change closure was not confirmed.",null)})}
                        else result.success(mapOf("version" to 1,"id" to id,"status" to "cancelled"))
                    }
                    "vaultInspect" -> {
                        if (!VaultInspectContract.accepts(call.arguments)) result.error("invalid_argument", "Invalid vault inspection request.", null)
                        else inspectVaultWithViewing(result)
                    }
                    "nativeCall" -> {
                        val payload = call.arguments as? ByteArray
                        result.success(nativeCall(payload))
                    }
                    "probeCapabilities" -> {
                        if (call.arguments != null) {
                            result.success(unverifiedProbe("Capability probe takes no arguments."))
                        } else {
                            probeExecutor.execute {
                                val response =
                                    runCatching { inspectCapabilities() }
                                        .getOrElse {
                                            unverifiedProbe("Capability probe failed.")
                                        }
                                runOnUiThread { result.success(response) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CAMERA_CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                if (call.method != "permission") {
                    result.notImplemented()
                } else if (call.arguments != null) {
                    result.error("invalid_argument", "permission takes no arguments.", null)
                } else if (!isForeground) {
                    result.error("camera_inactive", "Camera request is not active.", null)
                } else if (
                    ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) ==
                    PackageManager.PERMISSION_GRANTED
                ) {
                    result.success(true)
                } else if (custodyBusy) {
                    result.error("camera_resource_limit", "Camera request is busy.", null)
                } else {
                    val ticket = try { cameraPermission.reserve { outcome ->
                        outcome.fold({ result.success(it) }, { error ->
                            val code = if ((error as? VaultFailure)?.code == VaultFailureCode.INACTIVE)
                                "camera_inactive" else "camera_unavailable"
                            result.error(code, "Camera request did not complete.", null)
                        })
                    } } catch (error: Exception) {
                        val code = if ((error as? VaultFailure)?.code == VaultFailureCode.BUSY)
                            "camera_resource_limit" else "camera_unavailable"
                        result.error(code, "Camera request could not start.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        if (!cameraPermission.arm(ticket.requestCode)) {
                            cameraPermission.fail(ticket.requestCode)
                            return@setMethodCallHandler
                        }
                        accountHandler.postDelayed(
                            { cameraPermission.expire(ticket.requestCode) },
                            AndroidCameraPermissionGate.ARM_WINDOW_MS,
                        )
                        val reply = object : MethodChannel.Result {
                            override fun success(value: Any?) {
                                val accepted = value as? Map<*, *>
                                if (accepted?.keys != setOf("version", "accepted") ||
                                    accepted["version"] !is Int || accepted["version"] != 1 ||
                                    accepted["accepted"] != true ||
                                    !cameraPermission.markLaunched(ticket.requestCode)) {
                                    cameraPermission.fail(ticket.requestCode)
                                    return
                                }
                                try {
                                    requestPermissions(arrayOf(Manifest.permission.CAMERA), ticket.requestCode)
                                } catch (_: Exception) {
                                    cameraPermission.fail(ticket.requestCode)
                                }
                            }

                            override fun error(code: String, message: String?, details: Any?) {
                                cameraPermission.fail(ticket.requestCode)
                            }

                            override fun notImplemented() {
                                cameraPermission.fail(ticket.requestCode)
                            }
                        }
                        val channel = accountChannel
                        if (channel == null) cameraPermission.fail(ticket.requestCode)
                        else channel.invokeMethod(
                            "cameraPermissionTicketArmed",
                            mapOf("version" to 1),
                            reply,
                        )
                    }
                    catch (_: Exception) {
                        cameraPermission.fail(ticket.requestCode)
                    }
                }
            }
        flutterEngine.platformViewsController.registry.registerViewFactory(
            CAMERA_VIEW_TYPE,
            createQrCameraViewFactory(flutterEngine.dartExecutor.binaryMessenger),
        )
    }

    private fun retireCredentialEngine(flutterEngine: FlutterEngine) {
        if (credentialFlutterEngine === flutterEngine) {
            appAppearanceChannel?.dispose()
            appAppearanceChannel = null
            keyboardFrame?.dispose()
            keyboardFrame = null
            appPrivacyCover.protectForOsTransition()
            // Terminal children no longer reserve registry work, but their exact parent may still
            // retain a Current grant or an idle setup draft. Engine replacement must retire both.
            credentialFlutterEngine = null
            walletFlow?.close()
            interruptSetupFlow()
            wordDisplay?.interrupt()
            credentialOperationChannel?.close()
            credentialOperationChannel = null
            credentialOperations = null
            appPrivacyCover.detach(flutterEngine)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        retireCredentialEngine(flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val obscured =
            event.flags and
                (MotionEvent.FLAG_WINDOW_IS_OBSCURED or
                    MotionEvent.FLAG_WINDOW_IS_PARTIALLY_OBSCURED) != 0
        return if (obscured) false else super.dispatchTouchEvent(event)
    }

    private fun revealAccount(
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
                    nativeVault.cancel { cleanup ->
                        finishScope(scope, cleanup.isSuccess) {
                            result.error(if (cleanup.isSuccess) "vault_cancelled" else "vault_storage", null, null)
                        }
                    }
                }
            })
        } catch (failure: Exception) {
            finishScope(scope, true) { result.error(vaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null) }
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
            finishScope(scope, code != VaultFailureCode.STORAGE && !nativeVault.hasCleanupFault) {
                result.error(vaultChannelCode(code), "Account reveal did not complete.", null)
            }
        }
        val admitted = runCatching { rustAdmission.transition {
            cameraAdmissions.invalidate()?.invoke()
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
                nativeVault.cancel { cleanup -> failed(if (cleanup.isFailure) VaultFailureCode.STORAGE else (display.exceptionOrNull() as? VaultFailure)?.code ?: VaultFailureCode.NATIVE) }
                return@export
            }
            publishAccountDisplayAfterRetirement(
                nativeDisplay = display.getOrThrow(),
                id = id,
                discardResponse = nativeVault::discardResponse,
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

    private fun coverAccountDisplay() {
        accountObservation?.close()
        coverReviewDisplay()
    }

    private fun coverReviewDisplay(userCancelled: Boolean = false) {
        frozenPreview.clearAll()
        if (!userCancelled || !isForeground || !screenIsInteractive() || appPrivacyCover.held) appPrivacyCover.protectForOsTransition()
    }
    private fun revokeScan(kind: String, id: String, userCancelled: Boolean) {
        coverReviewDisplay(userCancelled)
        accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to kind, "id" to id))
    }

    override fun onStart() {
        super.onStart()
        autoLockOwner?.start(this)
    }

    override fun onResume() {
        super.onResume()
        flushClearedFailures()
        homePresentationEffects?.resume()
        autoLockOwner?.checkBeforeAdmission(AutoLockEvent.ACTIVE)
        if (!screenIsInteractive()) { cancelCredentialForScreenOff(); return }
        isForeground = true
        protectTransientOsCover()
        credentialOperations?.resume()
        recoveryOwner?.resume()
        retryWalletLockOnForeground()
        nativeVault.resume()
        // Transient inactivity revoked keep-awake. Reacquire it only for a
        // retained scan that is still live; its original deadline is unchanged.
        unifiedScans.restoreKeepAwake()
        sharedSpends.restoreKeepAwake()
        val cameraPermissionReturn = cameraPermission.resumeFromSystemPrompt()
        // A retained review, scan or input owner keeps custody busy; otherwise
        // reset the idle generic session.
        if (!cameraPermissionReturn && !custodyBusy) resetNativeSession()
        restoreInputKeepAwakeIfSafe()
    }

    private fun restoreInputKeepAwakeIfSafe() {
        val parent = setupFlow ?: return
        if (isForeground && nativeWindowFocused && screenIsInteractive() &&
            !isDestroyed && !isFinishing && !parent.isTerminal &&
            parent.snapshot()["phase"] == SetupBackupPhase.RESTORE_INPUT.wire &&
            recoveryOwner?.restoreInputActive == true) idlePreferences.beginSecret(parent)
    }

    private fun interruptScanOwners(preserveShared: Boolean = false) {
        requestKeepAwake.revokeAll()
        val passive = unifiedScans.passiveSelection(nativeScope?.id.orEmpty())
        unifiedScans.interrupt()
        if (!passive) {
            if (!preserveShared) sharedSpends.interrupt()
            addressScans.interrupt()
        }
    }

    override fun onPause() {
        launchDrawHold?.close()
        homePresentationEffects?.pause()
        protectTransientOsCover()
        isForeground = false
        autoLockOwner?.pause()
        val cameraPermissionTransition = cameraPermission.pauseForSystemPrompt()
        if (!cameraPermissionTransition) cameraPermission.background()
        retirePrivateForInactivity(cameraPermissionTransition, stopped = false)
        super.onPause()
    }

    override fun onStop() {
        appPrivacyCover.protectForOsTransition()
        autoLockOwner?.stop(this)
        retirePrivateForInactivity(preserveNativeVault = false, stopped = true)
        cameraPermission.background()
        super.onStop()
    }

    private fun retirePrivateForInactivity(preserveNativeVault: Boolean, stopped: Boolean) {
        if (!stopped) protectTransientOsCover() else appPrivacyCover.protectForOsTransition()
        isForeground = false
        lifecycleLockForegroundRetryPending = false
        frozenPreview.clearAll()
        requestKeepAwake.revokeAll()
        qrPresentation.revokeAll()
        if (!screenIsInteractive()) cancelCredentialForScreenOff()
        privateWorkEffects.applyRetirements()
        addressScans.applyRetirements()
        // Rust reports which exact owners remain live. Native only pauses their
        // OS resources and keeps their original cleanup owners.
        val liveWork = privateWorkEffects.hasLiveWork
        if (!liveWork) cancelBiometricConfigurationForLifecycle()
        if (!preserveNativeVault && !liveWork) {
            vaultInspectEpoch += 1
            if (stopped) nativeVault.stop() else nativeVault.pause()
        }
        val capture = currentCapture
        val scope = nativeScope
        // Retired work still owns its exact stopped/never-started receipt until
        // cleanup drains. Clearing admission here can erase a queued stop's proof.
        val retainedCapture = scope != null && privateWorkEffects.ownsRoot(scope.owner) &&
            (capture == null || capture.source.rootGeneration == scope.captureRootGeneration)
        if (retainedCapture) capture?.pauseTorch()
        else cameraAdmissions.invalidate()?.invoke()
        if (!liveWork && nativeScope == null && !preserveNativeVault) resetNativeSession()    }

    /**
     * A focus-only interval, such as a notification shade that does not pause the
     * Activity, still covers the scan in Flutter. Turn a lit torch off as for
     * transient inactivity and report its state when focus returns.
     */
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        nativeWindowFocused = hasFocus
        if (!hasFocus) {
            currentCapture?.pauseTorch()
            protectTransientOsCover()
        } else if (setupFlow?.displaySuspended == true) protectTransientOsCover()
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) currentCapture?.republishTorch()
        if (hasFocus) restoreInputKeepAwakeIfSafe()
    }

    override fun onUserLeaveHint() {
        if (cameraPermission.consumeExpectedUserLeaveHint()) {
            super.onUserLeaveHint()
            return
        }
        protectTransientOsCover()
        isForeground = false
        lifecycleLockForegroundRetryPending = false
        cameraPermission.background()
        frozenPreview.clearAll()
        requestKeepAwake.revokeAll()
        qrPresentation.revokeAll()
        // onPause/onStop report the actual OS event to Rust.
        super.onUserLeaveHint()
    }

    override fun onDestroy() {
        appAppearanceChannel?.dispose()
        appAppearanceChannel = null
        launchDrawHold?.close()
        launchDrawHold = null
        keyboardFrame?.dispose()
        keyboardFrame = null
        credentialOperationChannel?.close()
        credentialOperationChannel = null
        credentialOperations = null
        appPrivacyCover.destroy()
        credentialFlutterEngine = null
        homePresentationEffects?.dispose()
        homePresentationEffects = null
        isForeground = false
        vaultInspectEpoch += 1
        frozenPreview.clearAll()
        if (screenOffReceiverRegistered) {
            unregisterReceiver(screenOffReceiver)
            screenOffReceiverRegistered = false
        }
        if (autoLockOwner == null) lockWalletForLifecycle() else autoLockOwner?.detach(this)
        autoLockOwner = null
        walletFlow?.close()
        qrPresentation.revokeAll()
        interruptSetupFlow()
        recoveryOwner?.interrupt()
        if (!isChangingConfigurations) pendingSetupInterruption = null
        wordDisplay?.interrupt()
        extraWordInput?.close()
        interruptScanOwners()
        nativeVault.stop()
        cameraPermission.destroy()
        cameraAdmissions.invalidate()?.invoke()
        nativeScope?.takeUnless { it.kind == ScopeKind.RECOVERY && setupFlow != null ||
            it === biometricConfiguration?.scope }?.let { scope ->
            if (scope.committed) scope.owner.abandon() else scope.owner.close()
            if (nativeScope === scope) nativeScope = null
        }
        shutdownLifecycleLockOwner()
        super.onDestroy()
    }

    private fun experimentalSettingFor(method: String): ExperimentalSettings? = when (method) {
        "oneTimeAddressVerificationRead", "oneTimeAddressVerificationSet" -> oneTimeVerification
        else -> null
    }

    private fun handleExperimentalSettingCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        val settings = experimentalSettingFor(call.method) ?: return false
        val fields = call.arguments as? Map<*, *>
        val read = call.method.endsWith("Read")
        if (fields == null || fields["version"] !is Int || fields["version"] != 1 ||
            fields.keys != (if (read) setOf("version") else setOf("version", "enabled")) ||
            (!read && fields["enabled"] !is Boolean)) {
            result.error("invalid_argument", "Invalid experimental setting request.", null)
            return true
        }
        try {
            val enabled = if (read) settings.read()
                else settings.set(fields["enabled"] as Boolean)
            result.success(mapOf("version" to 1, "enabled" to enabled))
        } catch (failure: VaultFailure) {
            result.error(vaultChannelCode(failure.code), "Check the experimental setting before trying again.", null)
        }
        return true
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val cameraIndex = permissions.indexOf(Manifest.permission.CAMERA)
        val granted =
            cameraIndex >= 0 &&
                grantResults.getOrNull(cameraIndex) == PackageManager.PERMISSION_GRANTED
        cameraPermission.complete(requestCode, granted)
    }

    private fun nativeCall(payload: ByteArray?): ByteArray {
        if (payload == null || payload.size > MAX_NATIVE_BYTES) return INVALID_INPUT
        val command = payload.decodeJsonOrNull() ?: return INVALID_INPUT
        val op = command.optString("op")
        if (command.length() != 1 || command.opt("op") !is String || op != "reset") return INVALID_INPUT
        if (!isForeground) return SESSION_INACTIVE
        if (custodyFault) return NATIVE_UNAVAILABLE
        if (custodyBusy || nativeScope?.kind?.let { it != ScopeKind.GENERIC } == true) return SESSION_PENDING
        val existing = nativeScope
        val scope = existing ?: try { reserveScope(ScopeKind.GENERIC, java.util.UUID.randomUUID().toString()) }
            catch (_: Exception) { return SESSION_PENDING }
        return try {
            scope.owner.acquireUse().use {
                rustAdmission.dispatch(rustAdmission.ticket()) {
                    if (!isForeground || nativeScope !== scope || !scope.owner.isCurrent) return@dispatch SESSION_INACTIVE
                    scope.committed = true
                    val response = NativeBridge.call(payload).takeIf { it.size <= MAX_NATIVE_BYTES } ?: INTERNAL_ERROR
                    val ok = response.decodeJsonOrNull()?.optBoolean("ok", false) == true
                    if (ok) {
                        cameraAdmissions.invalidate()?.invoke()
                        finishScope(scope, true)
                    } else if (existing == null) {
                        val reset = NativeBridge.resetOwner()
                        finishScope(scope, reset)
                    }
                    response
                } ?: SESSION_INACTIVE
            }
        } catch (_: Throwable) {
            finishScope(scope, false)
            NATIVE_UNAVAILABLE
        } finally {
            if (existing == null && !scope.committed) finishScope(scope, true)
        }
    }

    private fun presentationNetwork()=if(VaultNetwork.selected()==VaultNetwork.MAINNET)0 else 1
    private fun configureVaultBiometrics(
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
        val binding = try { readSelectedCredentialBinding() }
        catch (_: Exception) {
            result.error("vault_unavailable", "The selected vault is unavailable.", null)
            return
        }
        val configured = try {
            if (signingPolicy == null) vaultBiometricsConfigured(binding.walletId)
            else AndroidVaultBiometrics.signingSettings(this, binding.walletId).second
        } catch (_: Exception) {
            binding.close()
            result.error("vault_storage", "Signing settings could not be read.", null)
            return
        }
        if (signingPolicy == WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS && !configured) {
            binding.close()
            result.error("vault_unavailable", "Extra security is off for this vault.", null)
            return
        }
        val scope = try { reserveScope(ScopeKind.WALLET, randomPrivateId()) }
        catch (_: Exception) {
            binding.close()
            result.error("vault_busy", "Biometric configuration is unavailable now.", null)
            return
        }
        val owner = BiometricConfigurationOwner(result, binding, configured, signingPolicy).apply {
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
            finishScope(scope, true) { result.error(vaultChannelCode((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE), null, null) }
            return
        }
        scope.credential = owner.operation
        scope.committed = true
        if (signingPolicy != null) {
            presentBiometricConfigurationCredential(owner)
            return
        }
        try {
            owner.selectedSession = currentBiometricSelection().also {
                if (it.size != 8 || it.all { byte -> byte == 0.toByte() })
                    throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            }
            val deadline = walletAuthorizationDeadline(SystemClock.elapsedRealtime())
            owner.authorizationDeadline = deadline
            owner.publicationTicket = owner.publicationLifetime.reserve(deadline)
            scheduleBiometricAuthorizationExpiry(owner)
            beginBiometricSettingsPrompt(owner)
        } catch (_: Exception) { settleBiometricConfiguration(owner, "cancelled") }
    }

    private fun presentBiometricConfigurationCredential(owner: BiometricConfigurationOwner) {
        val binding = owner.binding
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { credential, reply ->
            val attemptDeadline = owner.authorizationDeadline
                ?: walletAuthorizationDeadline(SystemClock.elapsedRealtime())
            owner.attemptState.start()
            val received: (Result<ByteArray?>) -> Unit = received@{ outcome ->
                if (biometricConfiguration !== owner || owner.settled.get()) {
                    val clean = releaseStaleBiometricAuthorization(outcome.getOrNull(), WalletNative::cancel)
                    if (!clean) latchBiometricCleanupFault()
                    val deferredStatus = owner.attemptState.finish()
                    try { reply(Result.failure(VaultFailure(if (clean) VaultFailureCode.CANCELLED
                        else VaultFailureCode.STORAGE))) }
                    finally { deferredStatus?.let { settleBiometricConfiguration(owner, it) } }
                    return@received
                }
                val packet = outcome.getOrNull()
                val replyOutcome = if (packet == null) Result.failure(outcome.exceptionOrNull()
                    ?: VaultFailure(VaultFailureCode.NATIVE))
                else try {
                    if (packet.size != 44) throw VaultFailure(VaultFailureCode.NATIVE)
                    val source = ByteBuffer.wrap(packet)
                    val status = source.int
                    val wait = source.long
                    val token = ByteArray(32).also(source::get)
                    if (status != 0) {
                        token.fill(0)
                        WalletReply(status, wait, ByteArray(32), ByteArray(0), ByteArray(0),
                            ByteArray(0)).use { throw walletRefusal(it) }
                    }
                    owner.authorization.fill(0)
                    owner.authorization = token
                    owner.authorizationDeadline = attemptDeadline
                    if (owner.publicationTicket == null)
                        owner.publicationTicket = owner.publicationLifetime.reserve(attemptDeadline)
                    scheduleBiometricAuthorizationExpiry(owner)
                    Result.success(null)
                } catch (failure: Exception) {
                    Result.failure(failure)
                } finally { packet.fill(0) }
                val deferredStatus = owner.attemptState.finish()
                try { reply(replyOutcome) }
                finally {
                    deferredStatus?.let { settleBiometricConfiguration(owner, it) }
                }
            }
            try {
                val fallback = owner.removalFallback
                if (fallback != null) nativeVault.authorizeBiometricRemovalFallback(
                    owner.binding, fallback, credential, attemptDeadline, received)
                else nativeVault.walletAction(3, credential, deadline = attemptDeadline,
                    biometricPresented = { ready -> owner.credentialOverlay?.prepareBiometrics(ready) ?: ready(false) },
                    completion = received)
            } catch (failure: Exception) {
                val deferredStatus = owner.attemptState.finish()
                try { reply(Result.failure(failure)) }
                finally {
                    deferredStatus?.let { settleBiometricConfiguration(owner, it) }
                }
            }
        }
        val completed: (Result<ByteArray?>) -> Unit = { outcome ->
            owner.credentialOverlay = null
            if ((outcome.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE)
                latchBiometricCleanupFault()
            if (outcome.isFailure || biometricConfiguration !== owner ||
                !biometricAuthorizationIsFresh(owner)) {
                settleBiometricConfiguration(owner, "cancelled")
            } else if (owner.signingPolicy != null || owner.wasConfigured && owner.removalFallback != null) {
                settleBiometricConfiguration(owner, "configured")
            } else settleBiometricConfiguration(owner, "cancelled")
        }
        owner.credentialOverlay = checkNotNull(owner.operation).credential(CredentialSecurityRequest(
            checkNotNull(owner.operation).operation, WalletPasscodePurpose.REAUTHORIZE, binding.method,
            deadline = { owner.authorizationDeadline },
            current = {
                biometricConfiguration === owner && !owner.settled.get() && !owner.revoked &&
                    owner.scope?.let { nativeScope === it && it.owner.isCurrent } == true &&
                    runCatching { readSelectedCredentialBinding().use { selected ->
                        selected.method == binding.method && selected.walletId.contentEquals(binding.walletId)
                    } }.getOrDefault(false)
            }, attempt = attempt, cancel = { done ->
                if (biometricConfiguration === owner && owner.scope === nativeScope) nativeVault.cancel(done)
                else done(if (nativeVault.hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(Unit))
            }, completed = completed,
        ))
    }

    private fun beginBiometricSettingsPrompt(owner: BiometricConfigurationOwner) {
        if (!biometricSelectionIsCurrent(owner) || owner.settled.get()) {
            settleBiometricConfiguration(owner, "cancelled")
            return
        }
        val generation = ++owner.promptGeneration
        val completed: (AndroidVaultBiometrics.Outcome) -> Unit = completed@{ outcome ->
            if (biometricConfiguration !== owner || owner.settled.get() || owner.promptGeneration != generation)
                return@completed
            owner.promptGeneration++
            owner.prompt = null
            if (outcome == AndroidVaultBiometrics.Outcome.STORAGE) latchBiometricCleanupFault()
            if (!biometricSelectionIsCurrent(owner)) settleBiometricConfiguration(owner, "cancelled")
            else if (outcome == AndroidVaultBiometrics.Outcome.SUCCESS)
                settleBiometricConfiguration(owner, "configured")
            else if (owner.wasConfigured && outcome in setOf(AndroidVaultBiometrics.Outcome.UNAVAILABLE,
                    AndroidVaultBiometrics.Outcome.INVALIDATED)) {
                owner.removalFallback = outcome
                presentBiometricConfigurationCredential(owner)
            } else settleBiometricConfiguration(owner, "cancelled")
        }
        val prompt = if (owner.wasConfigured) authenticateVaultBiometricsForRemoval(owner.binding, completed)
            else enrollVaultBiometrics(owner.binding, current = {
                !owner.settled.get() && biometricSelectionIsCurrent(owner)
            }, completed)
        if (biometricConfiguration === owner && !owner.settled.get() && owner.promptGeneration == generation)
            owner.prompt = prompt
        else if (runCatching { prompt?.close() }.isFailure) latchBiometricCleanupFault()
    }

    private fun biometricSelectionIsCurrent(owner: BiometricConfigurationOwner,
        deadline: Long? = owner.authorizationDeadline): Boolean {
        if (biometricConfiguration !== owner || owner.revoked ||
            !walletAuthorizationIsFresh(deadline, SystemClock.elapsedRealtime()) ||
            owner.scope?.let { nativeScope === it && it.owner.isCurrent } != true) return false
        return try {
            readSelectedCredentialBinding().use { current ->
                if (current.method != owner.binding.method || !current.walletId.contentEquals(owner.binding.walletId))
                    return false
            }
            owner.selectedSession?.let { expected ->
                val selected = currentBiometricSelection()
                try { if (!selected.contentEquals(expected)) return false }
                finally { selected.fill(0) }
            }
            true
        } catch (_: Exception) { false }
    }

    internal open fun currentBiometricSelection(): ByteArray = WalletPresentation.read().copySessionBytes()

    internal open fun vaultBiometricsConfigured(walletId: ByteArray): Boolean =
        AndroidVaultBiometrics.configuredForSettings(this, walletId)

    internal open fun authenticateVaultBiometricsForRemoval(
        binding: WalletCredentialBinding,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ): AutoCloseable? {
        val signal = AndroidVaultBiometrics.authenticateForRemoval(this, binding, completed)
        return signal?.let { AutoCloseable { it.cancel() } }
    }

    internal open fun enrollVaultBiometrics(
        binding: WalletCredentialBinding,
        current: () -> Boolean,
        completed: (AndroidVaultBiometrics.Outcome) -> Unit,
    ): AutoCloseable? = AndroidVaultBiometrics.enroll(this, binding, current, completed)

    internal open fun disableVaultBiometrics(walletId: ByteArray) =
        AndroidVaultBiometrics.disable(this, walletId)

    private fun cancelBiometricConfigurationForLifecycle() {
        val owner = biometricConfiguration ?: return
        owner.publicationLifetime.background()
        owner.revoked = true
        owner.credentialOverlay?.let {
            it.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
            return
        }
        settleBiometricConfiguration(owner, "cancelled")
    }

    private fun settleBiometricConfiguration(owner: BiometricConfigurationOwner, status: String) {
        val readyStatus = owner.attemptState.settle(status) ?: return
        if (!owner.settled.compareAndSet(false, true)) return
        owner.promptGeneration++
        val effectiveStatus = walletBiometricSettlementStatus(
            readyStatus,
            owner.authorizationDeadline,
            SystemClock.elapsedRealtime(),
        )
        owner.authorizationExpiry?.let(accountHandler::removeCallbacks)
        owner.authorizationExpiry = null
        val authorizationDeadline = owner.authorizationDeadline
        owner.authorizationDeadline = null
        if (effectiveStatus != "configured") owner.publicationLifetime.background()
        val credential = owner.credentialOverlay.also { owner.credentialOverlay = null }
        val prompt = owner.prompt.also { owner.prompt = null }
        if (runCatching { prompt?.close() }.isFailure) latchBiometricCleanupFault()
        credential?.interrupt(VaultFailure(VaultFailureCode.CANCELLED))
        if (effectiveStatus != "configured" && !owner.wasConfigured && owner.signingPolicy == null)
            disableBiometricConfiguration(owner)
        val token = owner.authorization
        owner.authorization = ByteArray(0)
        try { probeExecutor.execute {
            val released = token.isEmpty() || runCatching { WalletNative.cancel(token) }.getOrDefault(false)
            token.fill(0)
            val policyCommit = if (released && owner.signingPolicy != null && effectiveStatus == "configured") runCatching {
                fun current(): Boolean = biometricConfiguration === owner && !owner.revoked &&
                    owner.scope?.let { nativeScope === it && it.owner.isCurrent } == true &&
                    walletAuthorizationIsFresh(authorizationDeadline, SystemClock.elapsedRealtime())
                if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
                readSelectedCredentialBinding().use { selected ->
                    if (selected.method != owner.binding.method || !selected.walletId.contentEquals(owner.binding.walletId))
                        throw VaultFailure(VaultFailureCode.CANCELLED)
                }
                val ticket = owner.publicationTicket ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                owner.publicationLifetime.commit(ticket) {
                    AndroidVaultBiometrics.configureSigningPolicy(this, owner.binding.walletId,
                        owner.signingPolicy, current = ::current)
                    owner.policyCommitted = true
                }
            } else Result.success(Unit)
            if ((policyCommit.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE)
                latchBiometricCleanupFault()
            val biometricCommit = if (released && owner.signingPolicy == null && effectiveStatus == "configured")
                runCatching {
                    if (!biometricSelectionIsCurrent(owner, authorizationDeadline))
                        throw VaultFailure(VaultFailureCode.CANCELLED)
                    val ticket = owner.publicationTicket ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                    owner.publicationLifetime.commit(ticket) {
                        if (owner.wasConfigured) disableVaultBiometrics(owner.binding.walletId)
                        if (vaultBiometricsConfigured(owner.binding.walletId) != !owner.wasConfigured)
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        if (!biometricSelectionIsCurrent(owner, authorizationDeadline))
                            throw VaultFailure(VaultFailureCode.CANCELLED)
                        owner.biometricCommitted = true
                    }
                } else Result.success(Unit)
            if ((biometricCommit.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE)
                latchBiometricCleanupFault()
            accountHandler.post {
                try {
                    if (biometricConfiguration === owner) biometricConfiguration = null
                    if (released) {
                        val configured = if (owner.signingPolicy != null) owner.policyCommitted
                            else effectiveStatus == "configured" && owner.biometricCommitted && biometricCommit.isSuccess
                        if (owner.signingPolicy == null && !owner.wasConfigured && !configured)
                            disableBiometricConfiguration(owner)
                        finishBiometricConfigurationScope(owner) {
                            if (AndroidVaultStorageGate.process.hasCleanupFault) owner.result.error("vault_storage",
                                "Biometric configuration cleanup was not confirmed.", null)
                            else owner.result.success(mapOf(
                                "version" to 1, "status" to if (configured) "configured" else "cancelled"
                            ))
                        }
                    } else {
                        latchBiometricCleanupFault()
                        if (!owner.wasConfigured && owner.signingPolicy == null)
                            disableBiometricConfiguration(owner)
                        finishBiometricConfigurationScope(owner) {
                            owner.result.error("vault_storage", "Biometric configuration cleanup was not confirmed.", null)
                        }
                    }
                } finally {
                    owner.publicationLifetime.background()
                    owner.selectedSession?.fill(0)
                    owner.binding.close()
                }
            }
        } } catch (_: Exception) {
            token.fill(0)
            latchBiometricCleanupFault()
            if (biometricConfiguration === owner) biometricConfiguration = null
            try { finishBiometricConfigurationScope(owner) {
                owner.result.error("vault_storage", "Biometric configuration cleanup was not confirmed.", null)
            } }
            finally { owner.selectedSession?.fill(0); owner.binding.close() }
        }
    }

    private fun finishBiometricConfigurationScope(owner: BiometricConfigurationOwner, delivery: () -> Unit) {
        val scope = owner.scope.also { owner.scope = null }
        val finish = delivery
        if (scope == null) finish()
        else finishScope(scope, !AndroidVaultStorageGate.process.hasCleanupFault, finish)
    }

    private fun disableBiometricConfiguration(owner: BiometricConfigurationOwner) {
        try {
            disableVaultBiometrics(owner.binding.walletId)
        } catch (_: Exception) {
            latchBiometricCleanupFault()
        }
    }

    private fun biometricAuthorizationIsFresh(owner: BiometricConfigurationOwner): Boolean =
        walletAuthorizationIsFresh(owner.authorizationDeadline, SystemClock.elapsedRealtime())

    private fun scheduleBiometricAuthorizationExpiry(owner: BiometricConfigurationOwner) {
        owner.authorizationExpiry?.let(accountHandler::removeCallbacks)
        val deadline = owner.authorizationDeadline ?: return
        val expiry = Runnable {
            if (biometricConfiguration === owner && !owner.settled.get() &&
                !walletAuthorizationIsFresh(deadline, SystemClock.elapsedRealtime())) {
                owner.operation?.retire("expired")
                settleBiometricConfiguration(owner, "cancelled")
            }
        }
        owner.authorizationExpiry = expiry
        accountHandler.postDelayed(
            expiry,
            (deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0),
        )
    }

    private fun latchBiometricCleanupFault() {
        AndroidVaultStorageGate.process.block()
    }

    internal fun captureSecurityLogTicket(expected: String? = null): AndroidSecurityLogTicket? = runCatching {
        if (!isForeground || custodyFault) return null
        val context = nativeVault.passphraseContextKind()
        if (context == AndroidPassphraseContextKind.UNAVAILABLE) return null
        // The selection session answers in both vaults; the presentation read refuses
        // while an extra-word vault is open.
        fun session() = WalletPresentation.selectionSessionBytes().let { bytes ->
            try { bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) } } finally { bytes.fill(0) }
        }
        val session = session()
        if (expected != null && expected != session) return null
        // The extra-word vault's log lives only in Rust memory, bound to this hidden context.
        if (context == AndroidPassphraseContextKind.PASSPHRASE) {
            return AndroidSecurityLogTicket(WalletSecurityLog.hiddenBinding(session), session, hidden = true)
        }
        readSelectedCredentialBinding().use { identity ->
            if (session() != session || !isForeground || custodyFault ||
                nativeVault.passphraseContextKind() != AndroidPassphraseContextKind.BASE) return null
            AndroidSecurityLogTicket(identity.walletId.copyOf(), session)
        }
    }.getOrNull()
    internal fun securityLogTicketIsCurrent(ticket: AndroidSecurityLogTicket): Boolean {
        val current = captureSecurityLogTicket(ticket.session) ?: return false
        return try { current.hidden == ticket.hidden && current.walletId.contentEquals(ticket.walletId) } finally { current.walletId.fill(0) }
    }
    internal fun securityLogWorkerCurrent(ticket: AndroidSecurityLogTicket): Boolean =
        // Commands 30/31 check the session and the active extra-word context in Rust.
        isForeground && (ticket.hidden || WalletSecurityLog.isCurrent(ticket.session, ticket.walletId))
    /** Records wrong PIN or password entries a successful check reported, in the standard vault only. */
    internal fun recordClearedFailures(count: Int) = ClearedFailureReports.publish(count)
    /**
     * Writes waiting wrong-entry counts once the standard vault's log is reachable. An unlock can
     * still be settling when its reply arrives, so this retries briefly; the count also waits
     * across the extra-word vault and Activity recreation, and the next Security log request or
     * foreground return writes it.
     */
    internal fun flushClearedFailures() {
        accountHandler.post { flushClearedFailures(CLEARED_FAILURE_RETRIES) }
    }
    /** Main thread only: queues the waiting write now, so a log read queued next sees it. */
    internal fun flushClearedFailuresNow() = flushClearedFailures(CLEARED_FAILURE_RETRIES)
    private fun flushClearedFailures(retries: Int) {
        if (ClearedFailureReports.pending() == 0) return
        val ticket = captureSecurityLogTicket()
        if (ticket == null || ticket.hidden) {
            if (retries > 0) accountHandler.postDelayed({ flushClearedFailures(retries - 1) }, 250)
            return
        }
        val count = ClearedFailureReports.take()
        // The worker's currency check reads this ticket later, so it is not cleared here.
        WalletSecurityLog.forApp(this).record(ticket, SecurityEventKind.FAILED_UNLOCK, count,
            failed = { ClearedFailureReports.restore(count) }) { securityLogWorkerCurrent(ticket) }
    }
    internal fun securityLogOneTimeAddressVerification(): Boolean? =
        runCatching { oneTimeVerification.read() }.getOrNull()
    internal fun securityLogAutoLockDelay(): Int? =
        runCatching { AndroidAutoLock.read(presentationStore) }.getOrNull()
    internal fun securityLogExperimentalSetting(method: String): Boolean? =
        runCatching { experimentalSettingFor(method)?.read() }.getOrNull()
    internal fun postSecurityLogDelivery(delivery: () -> Unit): Boolean =
        accountHandler.post(delivery)

    private fun readPresentation(result:MethodChannel.Result) {
        if(!isForeground||custodyFault||custodyBusy){result.error("vault_inactive","Account name is unavailable now.",null);return}
        try {
            val selected=WalletPresentation.readForContext(nativeVault.passphraseContextKind())
            result.success(mapOf("version" to 2,"network" to presentationNetwork(),"accountName" to selected?.name,"session" to selected?.session))
        }catch(_:Exception){result.error("vault_storage","Account name could not be read.",null)}
    }
    private fun writeSlotPresentation(name:String,avatar:Int,session:String,result:MethodChannel.Result,avatarResult:Boolean=false,profileResult:Boolean=false) {
        if(!isForeground||custodyFault||custodyBusy||nativeVault.passphraseContextKind()!=AndroidPassphraseContextKind.BASE){result.error("vault_unavailable","Account name is unavailable now.",null);return}
        val expectedSession=PresentationRequest.sessionBytes(session)
        if(expectedSession==null){result.error("invalid_argument","Invalid account session.",null);return}
        val selected=try{WalletPresentation.read()}catch(_:Exception){expectedSession.fill(0);result.error("vault_storage","Account settings could not be read.",null);return}
        if(selected.session!=session){expectedSession.fill(0);result.error("vault_cancelled","Account settings changed. Open them again.",null);return}
        val scope=try{reserveScope(ScopeKind.WALLET,randomPrivateId())}catch(_:Exception){expectedSession.fill(0);result.error("vault_busy","Account name is unavailable now.",null);return}
        val bytes=name.toByteArray(Charsets.UTF_8)
        scope.committed=true
        try{nativeVault.writeWalletPresentation(bytes,avatar,expectedSession){outcome->
            outcome.getOrNull()?.fill(0)
            finishScope(scope,verifiedCustodyCleanup(outcome,nativeVault.hasCleanupFault)) {
                if(outcome.isFailure)result.error(vaultChannelCode((outcome.exceptionOrNull() as? VaultFailure)?.code?:VaultFailureCode.STORAGE),"Account settings could not be saved.",null)
                else try {
                    val stored = WalletPresentation.read()
                    val reply = mutableMapOf<String, Any?>(
                        "version" to 2, "network" to presentationNetwork(), "session" to stored.session,
                        (if (avatarResult) "avatar" else "accountName") to (if (avatarResult) stored.avatarId else stored.name),
                    )
                    if (profileResult) reply["avatar"] = stored.avatarId
                    result.success(reply)
                }
                catch(_:Exception){result.error("vault_storage","Account settings could not be read.",null)}
            }
        }}finally{bytes.fill(0);expectedSession.fill(0)}
    }
    private fun writePresentation(name:String,session:String,result:MethodChannel.Result,avatar:VaultAvatarId?=null) {
        try{writeSlotPresentation(name,avatar?.let { it.ordinal + 1 } ?: WalletPresentation.read().avatar,session,result,profileResult=avatar!=null)}
        catch(_:Exception){result.error("vault_storage","Account name could not be saved.",null)}
    }
    private fun handleWalletAvatar(call:MethodCall,result:MethodChannel.Result):Boolean {
        if(call.method !in setOf("vaultAvatarRead","vaultAvatarWrite"))return false
        val writing=call.method=="vaultAvatarWrite"
        val writeRequest=if(writing)VaultAvatarId.writeV2(call.arguments)else null
        if(if(writing)writeRequest==null else !PresentationRequest.slotRead(call.arguments)){result.error("invalid_argument","Invalid profile image request.",null);return true}
        if(!isForeground||custodyFault||custodyBusy){result.error("vault_unavailable","Profile image is unavailable now.",null);return true}
        try {
            if(nativeVault.passphraseContextKind()==AndroidPassphraseContextKind.PASSPHRASE) {
                if(writing)result.error("vault_unavailable","Profile image is unavailable now.",null)
                else result.success(mapOf("version" to 2,"network" to presentationNetwork(),"avatar" to null,"session" to null))
            }else {
                val selected=WalletPresentation.read()
                if(writing)writeSlotPresentation(selected.name?:"",VaultAvatarId.parse(checkNotNull(writeRequest).first)!!.ordinal+1,writeRequest.second,result,true)
                else result.success(mapOf("version" to 2,"network" to presentationNetwork(),"avatar" to selected.avatarId,"session" to selected.session))
            }
        }catch(_:Exception){result.error("vault_storage","Profile image could not be accessed.",null)}
        return true
    }
    internal fun reserveCamera(viewId: Int, handle: String): CameraAdmission? {
        if (!cameraAllowed(handle)) return null
        return cameraAdmissions.reserve(viewId, handle)
    }

    @Volatile private var currentCapture: ScanCaptureRecord? = null

    internal fun createCaptureRecord(admission: CameraAdmission, resources: ScanCaptureResources): ScanCaptureRecord? {
        val scope = nativeScope ?: return null
        if (!scope.owner.isCurrent || !isCameraActive(admission) || currentCapture?.presentationReleased == false) return null
        val sourceGeneration = if (admission.purpose == CameraPurpose.UNIFIED)
            unifiedScans.captureSourceGeneration(admission.handle) ?: return null else admission.generation
        val record = ScanCaptureRecord(ScanCaptureSource(scope.captureRootGeneration, scope.id, admission.handle,
            sourceGeneration, admission), resources)
        if (!cameraAdmissions.associateRecord(admission, record)) return null
        currentCapture = record
        if (admission.purpose == CameraPurpose.SHARED_SPEND && !sharedSpends.attachCapture(scope.id, admission.handle, record)) {
            record.failCleanup()
        }
        return record
    }

    internal fun acquireCaptureUse(record: ScanCaptureRecord): AndroidVaultStorageGate.Use? {
        val scope = nativeScope ?: return null
        if (currentCapture !== record || scope.captureRootGeneration != record.source.rootGeneration || !scope.owner.isCurrent) return null
        return scope.owner.acquireUse()
    }

    internal fun currentCameraConsumer(physical: CameraAdmission): CameraAdmission? = cameraAdmissions.currentConsumer(physical)

    /** firstVideoFrame metadata only. Do not reuse this read-only check for scan/start/ACK admission. */
    internal fun cameraPreviewPresentation(record: ScanCaptureRecord, physical: CameraAdmission,
        viewId: Int): CapturePreviewPresentation? {
        if (android.os.Looper.myLooper() != android.os.Looper.getMainLooper()) return null
        val scope = nativeScope ?: return null
        if (currentCapture !== record || record.source.admission !== physical || physical.viewId != viewId ||
            scope.captureRootGeneration != record.source.rootGeneration || scope.id != record.source.id || !scope.owner.isCurrent ||
            cameraAdmissions.recordFor(physical) !== record || !isForeground || custodyUnavailable ||
            sharedSpends.hasCleanupFault || unifiedScans.hasCleanupFault || addressScans.hasCleanupFault ||
            unifiedPrivacyId != null || addressPrivacyId != null ||
            appPrivacyCover.held) return null
        val consumer = cameraAdmissions.currentConsumer(physical) ?: return null
        if (consumer.token != physical.token || consumer.viewId != viewId || consumer.generation != physical.generation) return null
        return record.previewPresentation
    }

    internal fun canPublishCameraPreview(record: ScanCaptureRecord, physical: CameraAdmission,
        viewId: Int, expectedEpoch: Long): Boolean {
        val state = cameraPreviewPresentation(record, physical, viewId) ?: return false
        if (state.consumerEpoch != expectedEpoch) return false
        val consumer = cameraAdmissions.currentConsumer(physical) ?: return false
        if (state.ingressOpen) return isCameraActive(consumer)
        // The successful endpoint rebind can precede selection ACK. The same
        // visible preview is informational; its decoder ingress remains closed.
        val binding = state.pausedBinding ?: return false
        return physical.purpose == CameraPurpose.UNIFIED &&
            binding.rootGeneration == record.source.rootGeneration && binding.id == record.source.id &&
            binding.captureGeneration == physical.generation && binding.captureToken == physical.token &&
            binding.viewId == viewId && binding.consumerEpoch == expectedEpoch && binding.purpose == CameraPurpose.SHARED_SPEND &&
            consumer.handle == binding.handle && consumer.purpose == binding.purpose && cameraAdmissions.isActive(consumer)
    }

    internal fun cancelCaptureConsumer(record: ScanCaptureRecord, admission: CameraAdmission, reason: VaultFailureCode) {
        if (currentCapture !== record || nativeScope?.captureRootGeneration != record.source.rootGeneration ||
            cameraAdmissions.recordFor(admission) !== record) return
        when (admission.purpose) {
            CameraPurpose.UNIFIED -> unifiedScans.cameraFailure(admission.handle, reason)
            CameraPurpose.SHARED_SPEND -> sharedSpends.cancelHandle(admission.handle)
            CameraPurpose.RECEIVE_ADDRESS -> addressScans.cancelHandle(admission.handle)
        }
    }

    internal fun captureCleanupFailed(record: ScanCaptureRecord) {
        if (currentCapture !== record) return
        nativeScope?.takeIf { it.captureRootGeneration == record.source.rootGeneration }?.owner?.block()
        val recipient = WeakReference(this)
        val exactRecord = WeakReference(record)
        runOnUiThread {
            val owner = recipient.get()
            val capture = exactRecord.get()
            if (owner != null && capture != null) owner.deliverCaptureFault(capture)
        }
    }

    private fun deliverCaptureFault(record: ScanCaptureRecord) {
        if (currentCapture !== record || nativeScope?.captureRootGeneration != record.source.rootGeneration) return
        if (record.source.admission.purpose == CameraPurpose.UNIFIED)
            unifiedScans.cameraFailure(record.source.handle, VaultFailureCode.STORAGE)
    }

    private fun <T> joinCaptureCancellation(id: String, handle: String?,
        nativeCleanup: (ScanCaptureRecord?, (Result<T>) -> Unit) -> Unit, completion: (Result<T>) -> Unit) {
        val scope = nativeScope
        val record = currentCapture?.takeIf { it.source.id == id && it.source.rootGeneration == scope?.captureRootGeneration &&
            (handle == null || it.selectedBinding?.handle == handle || it.source.admission.purpose == CameraPurpose.SHARED_SPEND && it.source.handle == handle) }
        if (record == null) { nativeCleanup(null, completion); return }
        var captureResult: Result<Unit>? = null
        var nativeResult: Result<T>? = null
        var delivered = false
        fun deliverIfJoined() {
            if (delivered || captureResult == null || nativeResult == null) return
            delivered = true
            val capture = captureResult!!
            completion(if (capture.isFailure) Result.failure(capture.exceptionOrNull()!!) else nativeResult!!)
        }
        val closed: (Result<Unit>) -> Unit = { outcome -> runOnUiThread { captureResult = outcome; deliverIfJoined() } }
        val binding = record.selectedBinding
        val address = record.selectedAddressHandle
        try {
            if (binding != null) record.cancelSelected(binding, closed)
            else if (address != null) record.cancelSelectedAddress(record.source, address, closed)
            else record.close(closed)
        }
        catch (failure: Exception) { captureResult = Result.failure(failure) }
        nativeCleanup(record) { outcome -> runOnUiThread { nativeResult = outcome; deliverIfJoined() } }
    }

    private fun retireDirectCapture(id: String, handle: String? = null): Boolean {
        val record = currentCapture?.takeIf { it.source.id == id } ?: return true
        val scope = nativeScope ?: return false
        if (scope.captureRootGeneration != record.source.rootGeneration) return false
        if (handle != null && handle != (record.selectedBinding?.handle ?: record.source.handle)) return false
        if (record.source.admission.purpose == CameraPurpose.UNIFIED) return record.closedAndDrained
        return record.acknowledgeDirectHidden(record.source) && releaseCaptureSlot(record)
    }

    private fun releaseCaptureSlot(record: ScanCaptureRecord): Boolean {
        if (currentCapture !== record || !record.presentationReleased) return false
        val current = cameraAdmissions.recordFor(record.source.admission)
        if (current === record) { if (!cameraAdmissions.complete(record.source.admission)) return false }
        else if (cameraAdmissions.hasOwner) return false
        val scope = nativeScope?.takeIf { it.captureRootGeneration == record.source.rootGeneration }
        val terminal = scope?.pendingFinish
        if (scope != null && terminal != null) { scope.pendingFinish = null; finishScope(scope, terminal) }
        return true
    }

    internal fun attachCamera(admission: CameraAdmission, close: () -> Unit,
        stop: (((Result<CameraStopEvidence>) -> Unit) -> Unit)? = null, freeze: (() -> Boolean)? = null): Boolean =
        cameraAllowed(admission.handle) && cameraAdmissions.attach(admission, close, stop, freeze)

    internal fun freezeUnifiedPreview(admission: CameraAdmission, preview: androidx.camera.view.PreviewView): Boolean =
        isCameraActive(admission) && frozenPreview.freeze(admission, preview)
    internal fun observeSelectedPreview(admission: CameraAdmission, preview: androidx.camera.view.PreviewView): Boolean =
        isCameraActive(admission) && frozenPreview.observeSelected(admission, preview)

    internal fun ownsCamera(admission: CameraAdmission): Boolean = when (admission.purpose) {
        CameraPurpose.UNIFIED -> unifiedScans.ownsCamera(admission.handle)
        CameraPurpose.SHARED_SPEND -> sharedSpends.ownsCamera(admission.handle)
        CameraPurpose.RECEIVE_ADDRESS -> addressScans.ownsCamera(admission.handle)
    }

    internal fun acceptUnifiedCamera(admission: CameraAdmission, bytes: ByteArray): Boolean = rustAdmission.transition {
        if (admission.purpose != CameraPurpose.UNIFIED || !isCameraActive(admission)) { bytes.fill(0); false }
        else unifiedScans.frame(admission, bytes)
    }

    internal fun failUnifiedCamera(admission: CameraAdmission, code: VaultFailureCode) = rustAdmission.transition {
        if (admission.purpose == CameraPurpose.UNIFIED && cameraAdmissions.isActive(admission)) unifiedScans.cameraFailure(admission.handle, code)
    }
    internal fun unsupportedUnifiedCamera(admission: CameraAdmission) = rustAdmission.transition {
        if (admission.purpose == CameraPurpose.UNIFIED && isCameraActive(admission)) unifiedScans.unsupported(admission.handle)
    }

    internal fun isCameraActive(admission: CameraAdmission): Boolean =
        cameraAllowed(admission.handle) && cameraAdmissions.isActive(admission) &&
            cameraAdmissions.recordFor(admission)?.ingressOpen != false

    internal fun rejectSharedSpendCameraResource(admission: CameraAdmission): Boolean =
        admission.purpose == CameraPurpose.SHARED_SPEND && isCameraActive(admission) &&
            sharedSpends.rejectResourceLimit(admission.handle)

    private fun cameraAllowed(handle: String): Boolean =
        isForeground && !custodyUnavailable && !sharedSpends.hasCleanupFault &&
            !unifiedScans.hasCleanupFault && unifiedPrivacyId == null && (!unifiedScans.hasOwner || unifiedScans.allowsCamera(handle)) &&
            !addressScans.hasCleanupFault && addressPrivacyId == null &&
            (!sharedSpends.hasOwner || sharedSpends.allowsCamera(handle)) &&
            (!addressScans.hasOwner || addressScans.allowsCamera(handle))

    internal fun dispatchCameraFrame(admission: CameraAdmission, payload: ByteArray): ByteArray? {
        if (admission.purpose != CameraPurpose.SHARED_SPEND ||
            payload.size > MAX_NATIVE_BYTES || !isCameraActive(admission)) return null
        if (admission.purpose == CameraPurpose.SHARED_SPEND) {
            val progress = rustAdmission.transition {
                if (!isCameraActive(admission)) null else sharedSpends.scanFrame(admission.handle, payload)
            } ?: return null
            return progress.fold(
                { value -> JSONObject()
                    .put("ok", true)
                    .put("handle", admission.handle)
                    .put("status", if (value.complete) "preflightComplete" else "incomplete")
                    .put("uniqueFragments", value.uniqueFragments)
                    .put("expectedFragments", value.expectedFragments)
                    .toString().encodeToByteArray() },
                { error -> if ((error as? VaultFailure)?.code == VaultFailureCode.INACTIVE) return null
                    JSONObject()
                    .put("ok", false)
                    .put("handle", admission.handle)
                    .put("error", ((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT))
                    .toString().encodeToByteArray() },
            )
        }
        return null
    }

    internal fun acceptAddressCamera(admission: CameraAdmission, text: String): Boolean = rustAdmission.transition {
        admission.purpose == CameraPurpose.RECEIVE_ADDRESS && isCameraActive(admission) &&
            addressScans.acceptCandidate(admission.handle, text) { cameraAdmissions.completeIntake(admission) }
    }

    internal fun confirmAddressCameraStopped(admission: CameraAdmission): Boolean =
        admission.purpose == CameraPurpose.RECEIVE_ADDRESS && addressScans.cameraStopped(admission.handle)

    internal fun acceptSharedSpendPreflight(admission: CameraAdmission): Boolean =
        // CAPTURE_STOPPING deliberately closes isCameraActive/new-frame
        // admission. Only the exact still-owned camera may deliver the
        // terminal response that starts physical-stop observation.
        // A final frame that lands during transient inactivity still stops the
        // camera; the stage then waits behind the cover for hidden acknowledgement.
        admission.purpose == CameraPurpose.SHARED_SPEND && screenIsInteractive() && !custodyUnavailable &&
            !sharedSpends.hasCleanupFault && cameraAdmissions.isActive(admission) &&
            sharedSpends.allowsTerminalResponse(admission.handle)

    internal fun confirmSharedSpendCameraStopped(admission: CameraAdmission): Boolean = rustAdmission.transition {
        admission.purpose == CameraPurpose.SHARED_SPEND && cameraAdmissions.isActive(admission) &&
            cameraAdmissions.recordFor(admission)?.closedAndDrained == true && sharedSpends.cameraStopped(admission.handle)
    }

    internal fun cancelSharedSpendCamera(admission: CameraAdmission) {
        if (admission.purpose == CameraPurpose.SHARED_SPEND) sharedSpends.cancelHandle(admission.handle)
    }

    internal fun cancelAddressCamera(admission: CameraAdmission) {
        if (admission.purpose == CameraPurpose.RECEIVE_ADDRESS) addressScans.cancelHandle(admission.handle)
    }

    internal fun cancelCamera(admission: CameraAdmission) {
        if (!isCameraActive(admission)) return
        if (sharedSpends.cancelHandle(admission.handle)) return
        if (addressScans.ownsHandle(admission.handle)) { addressScans.cancelHandle(admission.handle); return }
        cameraAdmissions.clearHandle(admission.handle)?.invoke()
    }

    internal fun releaseCamera(admission: CameraAdmission) {
        if (cameraAdmissions.release(admission)) {
            frozenPreview.cameraDisposed(admission)
            if (admission.purpose == CameraPurpose.SHARED_SPEND) sharedSpends.cancelHandle(admission.handle)
            if (addressScans.ownsHandle(admission.handle)) addressScans.cancelHandle(admission.handle)
        }
    }

    private fun ByteArray.decodeJsonOrNull(): JSONObject? =
        runCatching { JSONObject(toString(Charsets.UTF_8)) }.getOrNull()

    private fun resetNativeSession() {
        if (custodyFault || AndroidVaultStorageGate.process.removalPending) return
        val existing = nativeScope
        if (existing != null && existing.kind != ScopeKind.GENERIC) return
        val scope = existing ?: try { reserveScope(ScopeKind.GENERIC, java.util.UUID.randomUUID().toString(), preserveSetupInterruption = true) }
            catch (_: Exception) { return }
        val reset = runCatching {
            scope.owner.acquireUse().use {
                rustAdmission.transition {
                    cameraAdmissions.invalidate()?.invoke()
                    scope.committed = true
                    NativeBridge.resetOwner()
                }
            }
        }.getOrDefault(false)
        finishScope(scope, reset)
    }

    private fun unverifiedProbe(reason: String): Map<String, Any> =
        linkedMapOf(
            "platform" to "android",
            "status" to "unverified",
            "physicalValidation" to false,
            "details" to listOf(reason),
            "profiles" to
                listOf("android-strongbox", "android-tee").map { id ->
                    ProfileResult(
                        id = id,
                        status = ProbeStatus.UNVERIFIED,
                        securityLevel = SecurityLevel.UNVERIFIED,
                        hardwareAuthentication = false,
                        reason = reason,
                    ).toMap()
                },
        )

    private fun inspectVaultWithViewing(result: MethodChannel.Result) {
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
        val ticket = rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        probeExecutor.execute {
            val inventory = inspectNativeInventory()
            val readiness = if (inventory.state == VaultInventoryState.LOCKED) {
                inspectVaultNativeEntry()
            } else null
            runOnUiThread {
                if (!isForeground || requestEpoch != vaultInspectEpoch || custodyBusy ||
                    !rustAdmission.isCurrent(ticket) || storageTicket == null ||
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
                        result.error(vaultChannelCode(checkNotNull(nativeEntry.second)),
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
        val viewingFailure = nativeVault.viewingInventoryFailure()
        val selectedWalletReady = runCatching {
            WalletPresentation.binding().also { it.fill(0) }
        }.isSuccess
        return VaultInspectContract.nativeEntry(
            viewingFailure,
            selectedWalletReady,
            sessionSelection.isDraining(),
        ) to viewingFailure
    }

    private fun lockVaultInspectSelection(
        requestEpoch: Long,
        result: MethodChannel.Result,
        completion: () -> Unit,
    ) {
        probeExecutor.execute {
            val locked = releaseWalletFlowNative(ByteArray(0), lockSelectedWallet = true)
            runOnUiThread {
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
                } else result.error(vaultChannelCode(failure?.code ?: VaultFailureCode.NATIVE),
                    "Vault inspection did not complete.", failure?.diagnostic?.wire())
            } else {
                val refreshedTicket = rustAdmission.ticket()
                val refreshedStorageTicket = AndroidVaultStorageGate.process.observationTicket()
                probeExecutor.execute {
                    val refreshed = inspectNativeInventory()
                    val refreshedEntry = if (refreshed.state == VaultInventoryState.LOCKED) {
                        inspectVaultNativeEntry().first
                    } else null
                    runOnUiThread {
                        if (requestEpoch != vaultInspectEpoch || custodyBusy ||
                            !rustAdmission.isCurrent(refreshedTicket) || refreshedStorageTicket == null ||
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

    private fun vaultChannelCode(code: VaultFailureCode): String = androidVaultChannelCode(code)

    private fun vaultChannelMessage(code: VaultFailureCode, fallback: String): String = when (code) {
        VaultFailureCode.UNSUPPORTED_REQUEST ->
            "Vizor Vault cannot read this request type. Update Vizor Vault, then scan a new request."
        VaultFailureCode.UNSUPPORTED_VERSION ->
            "Vizor Vault cannot read this request version. Update Vizor Vault, then scan a new request."
        else -> fallback
    }

    private fun randomPrivateId(): String = ByteArray(32).also(SecureRandom()::nextBytes)
        .joinToString("") { "%02x".format(it) }

    private companion object {
        const val CLEARED_FAILURE_RETRIES = 20
        val oneTimeVerificationProcessState = ExperimentalSettings.State()
        const val CHANNEL_NAME = "com.keplr.vizor.vault/native"
        const val CAMERA_CHANNEL_NAME = "com.keplr.vizor.vault/camera"
        const val CAMERA_VIEW_TYPE = "com.keplr.vizor.vault/qr-camera"
        const val MAX_NATIVE_BYTES = 256 * 1024
        const val MAX_CAMERA_RESULT_BYTES = 128 * 1024
        val INVALID_INPUT = "{\"ok\":false,\"error\":\"invalid_input\"}".encodeToByteArray()
        val SESSION_INACTIVE =
            "{\"ok\":false,\"error\":\"session_inactive\"}".encodeToByteArray()
        val SESSION_PENDING =
            "{\"ok\":false,\"error\":\"session_pending\"}".encodeToByteArray()
        val INTERNAL_ERROR = "{\"ok\":false,\"error\":\"internal_error\"}".encodeToByteArray()
        val NATIVE_UNAVAILABLE =
            "{\"ok\":false,\"error\":\"native_unavailable\"}".encodeToByteArray()
        val CAMERA_NATIVE_ERROR =
            "{\"ok\":false,\"error\":\"camera_native\"}".encodeToByteArray()
    }
}
