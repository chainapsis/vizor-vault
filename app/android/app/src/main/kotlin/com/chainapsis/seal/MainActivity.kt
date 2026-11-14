package com.chainapsis.seal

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
import android.os.PowerManager
import android.os.SystemClock
import android.view.MotionEvent
import android.view.ViewGroup
import android.view.WindowManager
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
import java.util.concurrent.Executors

internal fun verifiedCustodyCleanup(outcome: Result<*>, cleanupFault: Boolean): Boolean {
    if (cleanupFault) return false
    if (outcome.isSuccess) return true
    return (outcome.exceptionOrNull() as? VaultFailure)?.code
        ?.let { it != VaultFailureCode.STORAGE } == true
}

internal fun vaultLauncherIntent(component: ComponentName): Intent = Intent(Intent.ACTION_MAIN).apply {
    this.component = component
    addCategory(Intent.CATEGORY_LAUNCHER)
}

private val walletSelectionRetirementEpoch = java.util.concurrent.atomic.AtomicLong(0)

internal fun nextWalletSelectionRetiredEvent(): Map<String, Any> {
    val epoch = walletSelectionRetirementEpoch.incrementAndGet()
    check(epoch > 0)
    return linkedMapOf<String, Any>("version" to 1, "epoch" to epoch)
}

/** Joins native Lock with the exact Flutter-rendered retirement frame. */
internal class WalletRetirementCoverGate {
    private var epoch = 0L
    private var locked = false
    private var rendered = false

    fun begin(nextEpoch: Long) {
        require(nextEpoch > 0)
        if (nextEpoch <= epoch) return
        epoch = nextEpoch
        locked = false
        rendered = false
    }

    fun lockCompleted(completedEpoch: Long): Boolean {
        if (completedEpoch != epoch) return false
        locked = true
        return locked && rendered
    }

    fun rendered(reply: Any?): Boolean {
        val value = reply as? Map<*, *> ?: return false
        val replyEpoch = when (val candidate = value["epoch"]) {
            is Int -> candidate.toLong()
            is Long -> candidate
            else -> return false
        }
        if (value.keys != setOf("version", "epoch", "rendered") ||
            value["version"] !is Int || value["version"] != 1 ||
            replyEpoch != epoch ||
            value["rendered"] != true
        ) return false
        rendered = true
        return locked && rendered
    }

    fun isPending(): Boolean = epoch > 0 && !(locked && rendered)
}

internal fun shouldLockWalletForLifecycle(
    cameraPermissionTransition: Boolean,
): Boolean = !cameraPermissionTransition

internal fun dispatchWalletSystemBack(
    unlockVisible: Boolean,
    background: () -> Unit,
    close: () -> Unit,
) {
    if (unlockVisible) background() else close()
}

internal fun androidVaultChannelCode(code: VaultFailureCode): String = when (code) {
    VaultFailureCode.WALLET_FULL -> "vault_wallet_full"
    VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED -> "one_time_address_verification_disabled"
    VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE -> "one_time_address_verification_setting_unavailable"
    VaultFailureCode.UNSUPPORTED_REQUEST -> "vault_unsupported_request"
    VaultFailureCode.UNSUPPORTED_VERSION -> "vault_unsupported_version"
    else -> "vault_${code.name.lowercase(java.util.Locale.ROOT)}"
}

internal fun publishQrWithLifetime(
    lifetime: AndroidQrLifetime,
    now: () -> Long,
    retire: (((Result<Unit>) -> Unit) -> Unit),
    publish: (Map<String, Any>) -> Unit,
    failed: (VaultFailureCode) -> Unit,
) {
    val value = lifetime.channelValue(now())
    if (value != null) publish(value)
    else {
        var callbackEntered = false
        try {
            retire { cleanup ->
                callbackEntered = true
                failed(if (cleanup.isSuccess) VaultFailureCode.EXPIRED else VaultFailureCode.STORAGE)
            }
        } catch (_: Exception) {
            if (!callbackEntered) failed(VaultFailureCode.STORAGE)
        }
    }
}

internal fun publishAccountDisplayAfterRetirement(
    nativeDisplay: ByteArray,
    id: String,
    lifetime: AndroidQrLifetime,
    now: () -> Long = SystemClock::elapsedRealtime,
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
                val lifetimeValue = lifetime.channelValue(now())
                if (failure != null || lifetimeValue == null) {
                    failed(failure ?: VaultFailureCode.EXPIRED)
                } else {
                    beforePublish()
                    if (runCatching {
                            result.success(mapOf("version" to 1, "id" to id, "display" to display, "lifetime" to lifetimeValue))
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
    override fun onUserInteraction() {
        super.onUserInteraction()
        if (isForeground) idlePreferences.noteUserActivity()
    }

    private enum class ScopeKind { WALLET, NETWORK, RECOVERY, PHRASE, PASSPHRASE, ACCOUNT, REVIEW, SHARED_SPEND, ADDRESS, UNIFIED, GENERIC }
    private class NativeScope(var kind: ScopeKind, var id: String, val owner: AndroidVaultStorageGate.Owner,
        val captureRootGeneration: Long) {
        var committed = false
        var pendingFinish: Boolean? = null
    }
    @Volatile private var nativeScope: NativeScope? = null
    private fun reserveScope(kind: ScopeKind, id: String, preserveSetupInterruption: Boolean = false): NativeScope {
        if (nativeScope != null) throw VaultFailure(VaultFailureCode.BUSY)
        if (!preserveSetupInterruption) pendingSetupInterruption = null
        val generation = ScanCaptureRootGeneration.next()
        return NativeScope(kind, id, AndroidVaultStorageGate.process.reserveOwner(), generation).also { nativeScope = it }
    }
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
        runCatching(delivery)
    }
    private fun finishScope(kind: ScopeKind, id: String, verified: Boolean, delivery: () -> Unit) {
        val scope = nativeScope?.takeIf { it.kind == kind && it.id == id }
        if (scope != null) finishScope(scope, verified, delivery) else delivery()
    }
    private fun sharedSpendError(id: String, code: String) = mapOf(
        "version" to 1, "kind" to "sharedSpend", "id" to id,
        "phase" to "error", "result" to mapOf("code" to code),
    )
    private val probeExecutor = Executors.newSingleThreadExecutor()
    internal var lifecycleWalletLock: () -> Boolean = WalletNative::lock
    internal var lifecycleWalletLockNow: () -> Long = android.os.SystemClock::elapsedRealtime
    internal var lifecycleWalletLockPause: (Long) -> Unit = Thread::sleep
    private val presentationStore get() = AndroidVaultPresentationStore(VaultNamespace.directory(
        applicationContext.noBackupFilesDir.toPath(), "vault-presentation-v1"))
    private val oneTimeVerification by lazy {
        OneTimeAddressVerificationSettings(
            object : OneTimeAddressVerificationPreferenceStore {
                override fun read() = presentationStore.readOneTimeAddressVerification()
                override fun begin() = presentationStore.beginOneTimeAddressVerificationMutation()
                override fun write(enabled: Boolean) = presentationStore.writeOneTimeAddressVerification(enabled)
                override fun commit() = presentationStore.commitOneTimeAddressVerificationMutation()
            },
            rustAdmission,
            { isForeground && !custodyFault && !custodyBusy && nativeScope == null &&
                !cameraAdmissions.hasOwner && responseDisplayId == null && sharedDisplayId == null &&
                qrPreferenceRequestId == null },
            state = oneTimeVerificationProcessState,
            nativeSet = NativeBridge::oneTimeAddressVerificationPolicySet,
        )
    }

    private var qrPreferenceEpoch = 1L
    private var qrPreferenceRequestId: String? = null
    private var qrPreferencePolicyReady = false
    private var screenOffReceiverRegistered = false
    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SCREEN_OFF) cancelCredentialForScreenOff()
        }
    }
    private val walletLockDraining=java.util.concurrent.atomic.AtomicBoolean(false)
    private var walletLockTicket: WalletLockAdmission.Ticket? = null
    private val walletRetirementCoverGate = WalletRetirementCoverGate()
    private var walletEntryPrivacyCover: android.view.View? = null
    private var walletEntryLockFailureGuidance: android.view.View? = null

    private fun beginWalletRetirementCover(epoch: Long) {
        walletRetirementCoverGate.begin(epoch)
        walletEntryLockFailureGuidance?.let { (it.parent as? ViewGroup)?.removeView(it) }
        walletEntryLockFailureGuidance = null
        (walletEntryPrivacyCover as? android.widget.FrameLayout)?.let { cover ->
            if (cover.childCount == 0) addNativeVizorCoverMark(cover)
            return
        }
        val parent = findViewById<ViewGroup>(android.R.id.content)
        val cover = nativeVizorPrivacyCover(this)
        parent.addView(
            cover,
            ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        walletEntryPrivacyCover = cover
        addNativeVizorCoverMark(cover)
    }

    private fun showWalletLockFailureGuidance() {
        if (walletEntryLockFailureGuidance != null) return
        val cover = walletEntryPrivacyCover as? android.widget.FrameLayout ?: return
        cover.removeAllViews()
        val style = NativeVizorStyle(this)
        val guidance = NativeVizorText(this, 16f, 24f).apply {
            setText(R.string.native_wallet_lock_unconfirmed)
            setTextColor(style.heading)
            gravity = android.view.Gravity.CENTER
            importantForAccessibility = android.view.View.IMPORTANT_FOR_ACCESSIBILITY_YES
        }
        val padding = (32 * resources.displayMetrics.density).toInt()
        cover.addView(
            guidance,
            android.widget.FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                android.view.Gravity.CENTER,
            ).apply {
                leftMargin = padding
                rightMargin = padding
            },
        )
        walletEntryLockFailureGuidance = guidance
    }

    private fun releaseWalletRetirementCoverIfReady(ready: Boolean) {
        if (!ready) return
        walletEntryPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
        walletEntryPrivacyCover = null
        walletEntryLockFailureGuidance = null
    }

    private fun walletRetirementRendered(reply: Any?) {
        releaseWalletRetirementCoverIfReady(walletRetirementCoverGate.rendered(reply))
    }

    private fun publishWalletRetirement(
        method: String,
        retired: Map<String, Any> = nextWalletSelectionRetiredEvent(),
    ): Long {
        val epoch = retired.getValue("epoch") as Long
        beginWalletRetirementCover(epoch)
        accountChannel?.invokeMethod(
            method,
            retired,
            object : MethodChannel.Result {
                override fun success(result: Any?) = walletRetirementRendered(result)
                override fun error(code: String, message: String?, details: Any?) = Unit
                override fun notImplemented() = Unit
            },
        )
        return epoch
    }

    private fun retryWalletLockOnForeground() {
        if (AndroidWalletLockAdmission.process.isDraining()) lockWalletForLifecycle()
    }

    private fun shutdownLifecycleLockOwner() {
        walletLockTicket?.let { ticket ->
            if (AndroidWalletLockAdmission.process.abandon(ticket)) {
                AndroidViewingBootstrapState.invalidated()
            }
        }
        walletLockTicket = null
        probeExecutor.shutdownNow()
    }

    private fun lockWalletForLifecycle() {
        val admission = AndroidWalletLockAdmission.process
        val ticket = admission.begin() ?: return
        val retired = nextWalletSelectionRetiredEvent()
        val retirementEpoch = retired.getValue("epoch") as Long
        runOnUiThread {
            publishWalletRetirement("walletSelectionRetired", retired)
        }
        walletLockDraining.set(true)
        val locked = try {
            admission.lockIfCurrent(ticket, lifecycleWalletLock) ?: return
        } catch (_: Exception) {
            admission.complete(ticket, false)
            walletLockDraining.set(true)
            AndroidViewingBootstrapState.invalidated()
            runOnUiThread(::showWalletLockFailureGuidance)
            return
        }
        if (locked) {
            admission.complete(ticket, true)
            AndroidViewingBootstrapState.removed()
            walletLockDraining.set(false)
            runOnUiThread {
                releaseWalletRetirementCoverIfReady(
                    walletRetirementCoverGate.lockCompleted(retirementEpoch),
                )
            }
            return
        }
        walletLockTicket = ticket
        try { probeExecutor.execute {
            val deadline=lifecycleWalletLockNow()+120_000
            val clean=runCatching{
                var complete=false
                while (!complete && lifecycleWalletLockNow() < deadline) {
                    lifecycleWalletLockPause(10)
                    complete = admission.lockIfCurrent(ticket, lifecycleWalletLock)
                        ?: return@runCatching false
                }
                complete
            }.getOrDefault(false)
            val accepted = admission.complete(ticket, clean)
            runOnUiThread {
                if (walletLockTicket === ticket) walletLockTicket = null
                if (!accepted) return@runOnUiThread
                if (clean) {
                    AndroidViewingBootstrapState.removed()
                    releaseWalletRetirementCoverIfReady(
                        walletRetirementCoverGate.lockCompleted(retirementEpoch),
                    )
                }
                else {
                    AndroidViewingBootstrapState.invalidated()
                    showWalletLockFailureGuidance()
                }
                walletLockDraining.set(!clean)
            }
        } } catch (_: java.util.concurrent.RejectedExecutionException) {
            admission.complete(ticket, false)
            if (walletLockTicket === ticket) walletLockTicket = null
            walletLockDraining.set(true)
            AndroidViewingBootstrapState.invalidated()
            runOnUiThread(::showWalletLockFailureGuidance)
        }
    }
    private fun screenIsInteractive(): Boolean =
        (getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive == true
    private fun cancelCredentialForScreenOff() {
        isForeground = false
        cameraPermission.background()
        vaultInspectEpoch += 1
        frozenPreview.clearAll()
        nativeVault.retireForInactivity()
        lockWalletForLifecycle();walletFlow?.close()
        recoveryOverlay?.interrupt()
        phraseOverlay?.interrupt()
        passphraseOverlay?.close()
        if (qrPreferenceRequestId != null) {
            qrPreferenceEpoch += 1
            qrAutoClose.cancelAll()
        }
    }
    private val qrAutoClose by lazy {
        QrAutoClosePreferenceTransactionCoordinator(
            store = presentationStore,
            main = AndroidQrAutoCloseMainExecutor(),
            isIntentCurrent = { intent ->
                qrPreferenceRequestId == intent.id && qrPreferenceEpoch == intent.foregroundEpoch &&
                    screenIsInteractive() && isForeground
            },
            publish = { publication ->
                rustAdmission.transition {
                    val bytes = NativeBridge.qrLifetimePolicySet(if (publication.enabled) 1 else 2)
                    val packet = java.nio.ByteBuffer.wrap(bytes)
                    qrPreferencePolicyReady = bytes.size == 16 && packet.int == 0 &&
                        packet.int == if (publication.enabled) 1 else 2
                }
            },
        )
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
    internal val nativeVault: AndroidVaultCoordinator by lazy { createNativeVault(
        rustAdmission,
        { nativeScope?.owner ?: throw VaultFailure(VaultFailureCode.BUSY) },
        { cameraAdmissions.invalidate()?.invoke() },
    ) }
    private val reviewScans by lazy { AndroidVaultReviewScan(
        nativeVault, SystemVaultScheduler(), { isForeground }, { cameraAdmissions.hasOwner },
        { handle -> rustAdmission.transition { cameraAdmissions.beginScan(handle, CameraPurpose.REQUEST_REVIEW) } },
        { handle -> rustAdmission.transition { cameraAdmissions.clearHandle(handle)?.invoke() } },
        { handle -> rustAdmission.transition { NativeBridge.cancelNativeHandle(handle) } },
        { id ->
            qrPresentation.revoke(id)
            if (responseDisplayId == id) responseDisplayId = null
            reviewPrivacyId = id
            coverReviewDisplay()
            accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to "reviewScan", "id" to id))
        },
    ) }
    private val addressScans by lazy { AndroidVaultAddressScan(
        nativeVault, SystemVaultScheduler(), { isForeground }, { cameraAdmissions.hasOwner },
        { rustAdmission.transition { NativeBridge.beginAddressScan() } },
        { address -> NativeBridge.classifyAddressCandidate(address) },
        { handle -> rustAdmission.transition { cameraAdmissions.beginScan(handle, CameraPurpose.RECEIVE_ADDRESS) } },
        { handle -> rustAdmission.transition { cameraAdmissions.clearHandle(handle)?.invoke() } },
        { handle -> rustAdmission.transition { NativeBridge.cancelNativeHandle(handle) } },
        { id ->
            addressPrivacyId = id
            coverReviewDisplay()
            accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to "addressScan", "id" to id))
        },
        NativeBridge::signerNetwork,
    ) }
    private val sharedSpends: AndroidSharedSpendCoordinator by lazy { AndroidSharedSpendCoordinator(
        SystemVaultScheduler(), DirectSharedSpendNative, nativeVault, { isForeground },
        { handle -> rustAdmission.transition { cameraAdmissions.beginScan(handle, CameraPurpose.SHARED_SPEND) } },
        { handle -> rustAdmission.transition { cameraAdmissions.clearHandle(handle)?.invoke() } },
        { value -> deliverSharedSpendEvent(value) },
        beginKeepAwake = requestKeepAwake::begin,
        endKeepAwake = { requestKeepAwake.end(it) },
        approvalPresentationClear = frozenPreview::absent,
    ) }
    private val unifiedScans: AndroidUnifiedScanCoordinator by lazy { AndroidUnifiedScanCoordinator(
        SystemVaultScheduler(),
        object : UnifiedScanNative {
            override fun begin() = rustAdmission.transition { NativeBridge.unifiedScanBegin() }
            override fun messageType(fragment: ByteArray) = NativeBridge.urMessageType(fragment)
            override fun classifyAddress(address: ByteArray) = rustAdmission.transition { NativeBridge.classifyAddressCandidate(address) }
            override fun selectedNetwork() = rustAdmission.transition { NativeBridge.signerNetwork() }
            override fun adoptAddress(neutral: ByteArray, address: ByteArray) = rustAdmission.transition { NativeBridge.unifiedScanAdoptAddress(neutral, address) }
            override fun adoptSpend(neutral: ByteArray, fragment: ByteArray) = rustAdmission.transition { NativeBridge.unifiedScanAdoptSpend(neutral, fragment) }
            override fun adoptRound(neutral: ByteArray, fragment: ByteArray) = rustAdmission.transition { NativeBridge.unifiedScanAdoptRound(neutral, fragment) }
            override fun cancel(neutral: ByteArray) = rustAdmission.transition { NativeBridge.cancelNativeHandle(neutral) }
        },
        object : UnifiedScanTarget {
            override fun spend(id: String, first: UnifiedSpendAdoption, capture: ScanCaptureRecord,
                activate: Boolean): Result<Map<String, Any?>> = rustAdmission.transition {
                sharedSpends.adoptUnifiedSpend(id, first, capture, activate).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle, "phase" to "scanning",
                        "lifetime" to (adopted.lifetime.channelValue(SystemClock.elapsedRealtime()) ?: throw VaultFailure(VaultFailureCode.EXPIRED)),
                        "stagedFinalCandidate" to false, "signingRound" to false)
                }
            }
            override fun round(id: String, round: UnifiedRoundAdoption, capture: ScanCaptureRecord,
                activate: Boolean): Result<Map<String, Any?>> = rustAdmission.transition {
                sharedSpends.adoptUnifiedRound(id, round, capture, activate).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle, "phase" to "scanning",
                        "lifetime" to (adopted.lifetime.channelValue(SystemClock.elapsedRealtime()) ?: throw VaultFailure(VaultFailureCode.EXPIRED)),
                        "stagedFinalCandidate" to false, "signingRound" to true)
                }
            }
            override fun address(id: String, lease: AndroidQrLifetimeLease, address: ByteArray,
                stop: UnifiedStoppedTransfer, network: Int): Result<Map<String, Any?>> = rustAdmission.transition {
                addressScans.adoptCandidate(id, lease, address, stop, network).map { adopted ->
                    mapOf("version" to 1, "id" to id, "handle" to adopted.handle,
                        "lifetime" to (adopted.lifetime.channelValue(SystemClock.elapsedRealtime()) ?: throw VaultFailure(VaultFailureCode.EXPIRED)))
                }
            }
            override fun current(id: String, selection: String, handle: String) = when (selection) {
                "request" -> sharedSpends.ownsUnifiedRound(id, handle) || sharedSpends.ownsUnifiedSpend(id, handle)
                "address" -> addressScans.owns(id, handle)
                else -> false
            }
            override fun cameraStopped(id: String, handle: String) = rustAdmission.transition {
                (sharedSpends.ownsUnifiedRound(id, handle) || sharedSpends.ownsUnifiedSpend(id, handle)) &&
                    sharedSpends.cameraStopped(handle)
            }
            override fun cancel(id: String, selection: String, handle: String?, completion: (Result<Unit>) -> Unit) {
                if (handle == null || !current(id, selection, handle)) { completion(Result.success(Unit)); return }
                if (selection == "request" && sharedSpends.ownsUnifiedRound(id, handle)) {
                    sharedSpends.terminateRound(id) { completion(it.map { Unit }) }
                } else if (selection == "request") {
                    sharedSpends.cancelUnifiedSpend(id, handle, completion)
                }
                else addressScans.cancelAndDrain(id, completion)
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
        { id ->
            unifiedPrivacyId = id
            coverReviewDisplay()
            accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to "unifiedScan", "id" to id))
        },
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
        { reviewPrivacyCover != null || accountPrivacyCover != null || walletEntryPrivacyCover != null },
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
    internal open fun revokeNativeWalletAddition(current: () -> Boolean = { true }) =
        WalletNative.lockUntilSettled(current)
    internal open fun createRetirementRemoval(): AndroidVaultRemoval = AndroidVaultStore.removalForApp(applicationContext)
    internal open fun inspectCapabilities(): Map<String, Any> = CapabilityProbe(applicationContext).probe()
    internal open fun createQrCameraViewFactory(messenger: BinaryMessenger): PlatformViewFactory =
        QrCameraViewFactory(this, messenger)

    private var recoveryOverlay: AndroidRecoveryOverlay? = null
    private var walletFlow:AndroidWalletFlow?=null
    private var walletFlowId:String?=null
    private var walletFlowKind:Int?=null
    private var vaultInspectEpoch=0L
    private var phraseOverlay: AndroidPhraseOverlay? = null
    private var passphraseOverlay: AndroidPassphraseOverlay? = null
    private var retirementBack: AutoCloseable? = null
    private var phraseStarting = false
    private var phraseFault = false
    private var phraseBack: AutoCloseable? = null
    private var recoveryStarting = false
    private var recoveryFault = false
    private var recoveryBack: AutoCloseable? = null
    private var accountRevealId: String? = null
    private var accountDisplayId: String? = null
    private var responseDisplayId: String? = null
    private var sharedDisplayId: String? = null
    private var accountChannel: MethodChannel? = null
    private val accountHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var accountExpiry: Runnable? = null
    private var accountPrivacyCover: android.view.View? = null
    private var reviewPrivacyId: String? = null
    private var addressPrivacyId: String? = null
    private var unifiedPrivacyId: String? = null
    private var reviewPrivacyCover: android.view.View? = null
    private val custodyFault get() = currentCapture?.hasCleanupFault == true || AndroidVaultStorageGate.process.hasCleanupFault || recoveryFault || phraseFault || nativeVault.hasCleanupFault || reviewScans.hasCleanupFault || sharedSpends.hasCleanupFault || addressScans.hasCleanupFault || unifiedScans.hasCleanupFault
    private val custodyUnavailable get() = walletFlow != null || walletLockDraining.get() || AndroidWalletLockAdmission.process.isDraining() || AndroidVaultStorageGate.process.hasForeignOwner(nativeScope?.owner) || AndroidVaultStorageGate.process.removalPending || AndroidVaultStorageGate.process.hasCleanupFault || nativeVault.isBusy || recoveryStarting || recoveryOverlay != null || phraseStarting || phraseOverlay != null || passphraseOverlay != null || accountRevealId != null || accountDisplayId != null || recoveryFault || phraseFault || nativeVault.hasCleanupFault
    private val custodyBusy get() = frozenPreview.hasOwner || custodyUnavailable || reviewScans.hasOwner || reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault || reviewPrivacyId != null ||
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

    private fun switchNetwork(target: VaultNetwork, expectedSession: ByteArray, result: MethodChannel.Result) {
        if (!isForeground || custodyBusy || nativeScope != null || cameraAdmissions.hasOwner || responseDisplayId != null) {
            expectedSession.fill(0)
            result.error(if (isForeground) "vault_busy" else "vault_inactive", "Finish the current step before switching networks.", null)
            return
        }
        val scope = try { reserveScope(ScopeKind.NETWORK, randomPrivateId()) }
            catch (_: Exception) { expectedSession.fill(0); result.error("vault_busy", "Finish the current step before switching networks.", null); return }
        val epoch = runtimeNetworkState()["epoch"] as Long
        val deadline = android.os.SystemClock.elapsedRealtime() + 120_000
        var token: ByteArray? = null
        var generation: ByteArray? = null
        fun sessionCurrent(): Boolean = runCatching {
            val current = WalletPresentation.selectionSessionBytes()
            try { current.contentEquals(expectedSession) } finally { current.fill(0) }
        }.getOrDefault(false)
        fun current() = nativeScope === scope && scope.owner.isCurrent && isForeground &&
            android.os.SystemClock.elapsedRealtime() < deadline && runtimeNetworkState()["epoch"] == epoch
        fun finish(failure: Throwable?) {
            var terminal = failure
            if (terminal == null) try {
                if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
                val observed = inspectOwnedNativeInventory(scope.owner)
                val expected = generation ?: throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                if (observed.state != VaultInventoryState.LOCKED ||
                    !WalletPresentation.binding(checkNotNull(token)).contentEquals(expected)) {
                    throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                }
                val status = rustAdmission.transition { NativeBridge.networkSwitchCommit(checkNotNull(token)) }
                if (status != 0) throw VaultFailure(if (status == 4) VaultFailureCode.BUSY else VaultFailureCode.NATIVE)
                token?.fill(0); token = null
                AndroidViewingBootstrapState.ready()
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
                    AndroidViewingBootstrapState.invalidated()
                }
            }
            finishScope(scope, released) {
                if (error == null) result.success(runtimeNetworkState())
                else result.error("vault_${AndroidVaultStore.failureCode(error as? Exception ?: Exception()).name.lowercase(java.util.Locale.ROOT)}",
                    "The network could not be changed.", null)
            }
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
                if (NativeBridge.networkBindCurrent(identity) != 0) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                identity

            }
            runOnUiThread {
                if (staged.isFailure) { finish(staged.exceptionOrNull()); return@runOnUiThread }
                if (!current()) { finish(VaultFailure(VaultFailureCode.CANCELLED)); return@runOnUiThread }
                generation = staged.getOrNull()
                val packet = NativeBridge.networkSwitchBegin(target.wire.toInt(), checkNotNull(generation))
                if (packet.size != 40 || java.nio.ByteBuffer.wrap(packet).int != 0) {
                    finish(VaultFailure(if (packet.size >= 4 && java.nio.ByteBuffer.wrap(packet).int == 4)
                        VaultFailureCode.BUSY else VaultFailureCode.NATIVE)); return@runOnUiThread
                }
                token = packet.copyOfRange(4, 36)
                val needsRead = java.nio.ByteBuffer.wrap(packet, 36, 4).int
                packet.fill(0)
                if (needsRead == 0) finish(null)
                else if (needsRead == 1) nativeVault.prepareNetworkEntry(checkNotNull(token)) {
                    finish(it.exceptionOrNull())
                } else finish(VaultFailure(VaultFailureCode.NATIVE))
            }
        }
    }

    private fun startOwnedScan(kind: ScopeKind, id: String, result: MethodChannel.Result,
        responseProfile: String? = null,
        occupied: () -> Boolean, begin: ((Result<Pair<String, AndroidQrLifetime>>) -> Unit) -> Unit) {
        val scope = try { reserveScope(kind, id) }
            catch (error: Exception) {
                result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Scan is unavailable now.", null)
                return
            }
        scope.committed = true
        try { begin { outcome ->
            fun deliver() = outcome.fold(
                { accepted ->
                    val lifetime = accepted.second.channelValue(SystemClock.elapsedRealtime())
                    if (lifetime == null) result.error("vault_expired", "Scan expired. Start a new scan.", null)
                    else result.success(buildMap {
                        put("version", 1); put("id", id); put("handle", accepted.first)
                        put("lifetime", lifetime)
                        responseProfile?.let { put("profile", it) }
                    })
                },
                { error -> result.error("vault_${((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT)}", "Scan did not complete.", null) },
            )
            if (!occupied()) finishScope(scope, !custodyFault, ::deliver)
            else if (runCatching(::deliver).isFailure) {
                // No start response reached Flutter, so no scan camera/review
                // was admitted there. Close exact native state before releasing.
                fun closed(cleanup: Result<Boolean>) {
                    if (cleanup.isSuccess) clearScanPrivacy(kind, id)
                    finishScope(scope, cleanup.isSuccess && !custodyFault)
                }
                val unpublished = outcome.isFailure || outcome.getOrNull()?.let { accepted ->
                    if (kind == ScopeKind.REVIEW) reviewScans.allowsCamera(accepted.first) else addressScans.allowsCamera(accepted.first)
                } == true
                if (!unpublished) {
                    if (kind == ScopeKind.REVIEW) reviewScans.cancel(id) else addressScans.cancel(id)
                    finishScope(scope, false)
                    return@begin
                }
                if (kind == ScopeKind.REVIEW) {
                    reviewScans.cancel(id)
                    reviewScans.acknowledgeHidden(id, ::closed)
                } else {
                    addressScans.cancel(id)
                    addressScans.acknowledgeHidden(id, ::closed)
                }
            }
        } } catch (_: Throwable) {
            finishScope(scope, false) { result.error("vault_storage", "Scan ownership was not confirmed.", null) }
        }
    }

    private fun clearScanPrivacy(kind: ScopeKind, id: String) {
        if (kind == ScopeKind.REVIEW && reviewPrivacyId == id) reviewPrivacyId = null
        if (kind == ScopeKind.ADDRESS && addressPrivacyId == id) addressPrivacyId = null
        if (reviewPrivacyId == null && addressPrivacyId == null && unifiedPrivacyId == null) {
            reviewPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
            reviewPrivacyCover = null
        }
    }

    internal fun startReviewScan(
        id: String,
        result: MethodChannel.Result,
        profile: VaultReviewProfile = VaultReviewProfile.ORDINARY,
    ) = startOwnedScan(
        ScopeKind.REVIEW,
        id,
        result,
        profile.takeIf { it != VaultReviewProfile.ORDINARY }?.wireName,
        { reviewScans.hasOwner },
    ) { completion -> reviewScans.start(id, profile) { completion(it.map { value -> value.handle to value.lifetime }) } }
    internal fun startAddressScan(id: String, result: MethodChannel.Result) =
        startOwnedScan(ScopeKind.ADDRESS, id, result, null, { addressScans.hasOwner }) { completion -> addressScans.start(id) { completion(it.map { value -> value.handle to value.lifetime }) } }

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
            { started -> publishQrWithLifetime(
                started.lifetime, SystemClock::elapsedRealtime,
                retire = { completion -> sharedSpends.cancelRoundScan(id, started.handle) { completion(it.map { Unit }) } },
                publish = { lifetime -> result.success(mapOf(
                    "version" to 1, "id" to id, "handle" to started.handle,
                    "phase" to "scanning", "lifetime" to lifetime,
                    "stagedFinalCandidate" to started.stagedFinalCandidate,
                    "signingRound" to true,
                )) },
                failed = { code ->
                    val deliver = { result.success(sharedSpendError(id, code.name.lowercase(java.util.Locale.ROOT))) }
                    if (sharedSpends.hasOwner) deliver()
                    else finishScope(scope, !sharedSpends.hasCleanupFault && code != VaultFailureCode.STORAGE, deliver)
                },
            ) },
            { failure ->
                val deliver = {
                    val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
                    result.success(sharedSpendError(id, code.name.lowercase(java.util.Locale.ROOT)))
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
            "cancelSigningScan" -> round ||
                (id != null && handle != null && sharedSpends.ownsUnifiedRound(id, handle)) ||
                capturedRound
            else -> false
        }
        if (!selected) return false
        fun invalid() = result.error("invalid_argument", "Invalid signing request.", null)
        fun failed(error: Throwable) {
            val code = (error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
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
        val cleanupScope = nativeScope?.takeIf { it.kind == ScopeKind.SHARED_SPEND && it.id == id }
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
                else sharedSpends.acknowledgeRoundHidden(id, handle) { it.fold(::reply, ::failed) }
            }
            "finishSharedSpend" -> {
                val review = source?.get("reviewId") as? String
                val binding = source?.get("binding") as? String
                if (!exact("reviewId", "binding") || review == null || !CameraFramePolicy.isValidHandle(review) ||
                    binding == null || !CameraFramePolicy.isValidHandle(binding)) invalid()
                else sharedSpends.finishRound(id, review, binding) { it.fold(::reply, ::failed) }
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
                if (!exact("handle") || handle == null || !CameraFramePolicy.isValidHandle(handle)) invalid()
                else if (cleanupScope != null && currentCapture?.let { it.source.rootGeneration == cleanupScope.captureRootGeneration &&
                    it.source.id == id && (it.selectedBinding?.handle ?: it.source.handle) != handle } == true &&
                    !sharedSpends.ownsUnifiedRound(id, handle)) {
                    result.success(mapOf("version" to 1, "id" to id, "status" to "absent"))
                }
                else joinCaptureCancellation(id, handle, { record, done ->
                    if (record != null) sharedSpends.cancelCapturedRoundScan(id, handle, record, done)
                    else sharedSpends.cancelRoundScan(id, handle, done)
                }) { outcome -> outcome.fold(
                    { retained ->
                        val deliver = { result.success(mapOf("version" to 1, "id" to id, "status" to if (retained) "revoked" else "absent")) }
                        if (sharedSpends.hasOwner) deliver() else finishClosed(deliver)
                    }, ::failed,
                ) }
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
        if (unifiedPrivacyId == null && addressPrivacyId == null && reviewPrivacyId == null) {
            reviewPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
            reviewPrivacyCover = null
        }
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
            joinCaptureCancellation(id, null, { _, done -> addressScans.cancelAndDrain(id) { done(it.map { owned }) } }) { cleanup ->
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
                    else if (!captureClosed) result.error("vault_storage", "Camera closure was not confirmed.", null)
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
                    else mailbox.read(binding, SystemClock.elapsedRealtime())
                } else if (binding == null || mailbox == null) mapOf("version" to 1, "id" to command.id,
                    "handle" to command.handle, "revision" to command.revision, "status" to "changed")
                else mailbox.consume(binding, command.revision!!, SystemClock.elapsedRealtime())
                }
                value.fold(result::success, ::failed)
            }
            "acknowledgeUnifiedScanSelection" -> deliver(rustAdmission.transition { unifiedScans.selection(command) })
            "cancelUnifiedScan" -> rustAdmission.transition { unifiedScans.cancel(command, ::deliver) }
            "acknowledgeUnifiedScanCancelledHidden" -> rustAdmission.transition { unifiedScans.cancelledHidden(command, ::deliver) }
        }
        return true
    }

    private fun presentWalletAction(kind:Int,id:String=randomPrivateId(),walletName:String?=null,completion:(Result<Unit>)->Unit) {
        if(!isForeground||custodyBusy||custodyFault||walletFlow!=null){completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)));return}
        val scope=try{reserveScope(ScopeKind.WALLET,id)}catch(error:Exception){completion(Result.failure(error));return}
        lateinit var flow:AndroidWalletFlow
        flow=AndroidWalletFlow(this,nativeVault,probeExecutor,kind,walletName){outcome->
            if(walletFlow===flow){walletFlow=null;walletFlowId=null;walletFlowKind=null;retirementBack?.close();retirementBack=null}
            finishScope(scope,verifiedCustodyCleanup(outcome,nativeVault.hasCleanupFault)){completion(outcome)}
        }
        walletFlow=flow;walletFlowId=id;walletFlowKind=kind
        scope.committed=true
        flow.present()
        if(Build.VERSION.SDK_INT>=33)retirementBack=RecoveryBack.register(this){handleWalletFlowBack(flow)}
    }

    private fun handleWalletFlowBack(flow: AndroidWalletFlow) {
        dispatchWalletSystemBack(
            unlockVisible = walletFlow === flow && walletFlowKind == 1,
            background = { moveTaskToBack(true) },
            close = flow::close,
        )
    }
    internal fun presentRetirement(id:String,completion:(Result<VaultRetirementOutcome>)->Unit) {
        val name=try{WalletPresentation.read().name}catch(error:Exception){completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE)));return}
        presentWalletAction(5,id,walletName=name){outcome->
            completion(outcome.fold({Result.success(VaultRetirementOutcome.REMOVED)},{error->
                if((error as? VaultFailure)?.code==VaultFailureCode.CANCELLED)Result.success(VaultRetirementOutcome.CANCELLED)else Result.failure(error)
            }))
        }
    }

    internal fun handleBeginWalletAddition(arguments: Any?, result: MethodChannel.Result) {
        if (!PresentationRequest.read(arguments)) {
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
                        // Conceal the selected wallet before Rust starts retiring
                        // it. The frame ACK is presentation evidence, not authority.
                        val retirementEpoch = publishWalletRetirement("walletAdditionRetired")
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
                                    AndroidViewingBootstrapState.removed()
                                    releaseWalletRetirementCoverIfReady(
                                        walletRetirementCoverGate.lockCompleted(retirementEpoch),
                                    )
                                } else {
                                    if (owner.isCurrent) owner.block()
                                    AndroidViewingBootstrapState.invalidated()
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

    internal open fun presentRecovery(
        mode: AndroidRecoverySession.Mode, profile: AndroidVaultProfile, completion: (Result<Unit>) -> Unit,
    ) {
        if (!isForeground) { completion(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))); return }
        if (recoveryCustodyFault()) {
            completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return
        }
        if (recoveryCustodyBusy()) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        val scope = try { reserveScope(ScopeKind.RECOVERY, java.util.UUID.randomUUID().toString()) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        recoveryStarting = true
        var session: AndroidRecoverySession? = null
        var presented: AndroidRecoveryOverlay? = null
        var reported = false
        var presentationFailure: Result<Unit>? = null
        var entryAuthorization: RecoveryEntryAuthorization? = null
        fun finish(outcome: Result<Unit>) {
            val verified = (outcome.exceptionOrNull() as? VaultFailure)?.code != VaultFailureCode.STORAGE &&
                !recoveryCustodyFault()
            finishScope(scope, verified) { completion(outcome) }
            pendingSetupInterruption = RecoverySetupInterruption.confirmed(
                mode,
                outcome,
                verified && nativeScope == null,
            )
        }
        fun report(result: Result<Unit>) {
            if (reported) return
            reported = true
            val outcome = presentationFailure ?: result
            if (entryAuthorization != RecoveryEntryAuthorization.CLAIMED_ADDITION || outcome.isSuccess) {
                finish(outcome)
                return
            }
            // Revoke the exact claimed permission before releasing its storage
            // owner. A stale cleanup cannot reach a successor owner.
            probeExecutor.execute {
                val revoked = runCatching {
                    revokeNativeWalletAddition { scope.owner.isCurrent }
                }
                runOnUiThread {
                    finish(
                        if (revoked.isSuccess) outcome
                        else Result.failure(VaultFailure(VaultFailureCode.STORAGE)),
                    )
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
                        claimNativeWalletAdditionRecovery()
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
            session = AndroidRecoverySession(recoveryNative, android.os.SystemClock::elapsedRealtime, mode)
            lateinit var overlay: AndroidRecoveryOverlay
            overlay = AndroidRecoveryOverlay(this, session!!, profile, nativeVault, idle = idlePreferences) { result ->
                if (recoveryOverlay === overlay) recoveryOverlay = null
                recoveryBack?.close()
                recoveryBack = null
                if ((result.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE) recoveryFault = true
                report(result)
            }
            presented = overlay
            recoveryOverlay = overlay
            overlay.present(findViewById<ViewGroup>(android.R.id.content))
            if (Build.VERSION.SDK_INT >= 33) recoveryBack = RecoveryBack.register(this) { overlay.handleBack() }
        } catch (error: Exception) {
            val cleanup = runCatching { session?.close() }
            recoveryOverlay = null
            val code = if (cleanup.isFailure) VaultFailureCode.STORAGE else AndroidVaultStore.failureCode(error)
            if (code == VaultFailureCode.STORAGE) recoveryFault = true
            presentationFailure = Result.failure(VaultFailure(code))
            if (presented != null) presented.close() else report(presentationFailure)
        } finally { recoveryStarting = false }
    }

    internal fun handleRecoveryLaunch(arguments: Any?, result: MethodChannel.Result) {
        val launch = RecoveryLaunch.parse(arguments)
        if (launch == null) {
            result.error("invalid_argument", "Invalid recovery launch.", null)
            return
        }
        if (!isForeground) {
            result.error("vault_inactive", "Recovery is unavailable now.", null)
            return
        }
        if (recoveryCustodyFault()) {
            result.error("vault_storage", "Recovery cleanup was not confirmed.", null)
            return
        }
        if (recoveryCustodyBusy()) {
            result.error("vault_busy", "Recovery is unavailable now.", null)
            return
        }
        val ticket = rustAdmission.ticket()
        val storageTicket = AndroidVaultStorageGate.process.observationTicket()
        probeExecutor.execute {
            val inventory = inspectNativeInventory()
            runOnUiThread {
                when {
                    recoveryCustodyFault() ->
                        result.error("vault_storage", "Recovery cleanup was not confirmed.", null)
                    !isForeground || !rustAdmission.isCurrent(ticket) || storageTicket == null ||
                        !AndroidVaultStorageGate.process.isObservationCurrent(storageTicket) ->
                        result.error("vault_inactive", "Recovery was interrupted.", null)
                    recoveryCustodyBusy() ->
                        result.error("vault_busy", "Recovery is unavailable now.", null)
                    inventory.state !in setOf(VaultInventoryState.EMPTY, VaultInventoryState.LOCKED) ->
                        result.error("vault_storage", "Vault storage could not be opened.", null)
                    else -> presentRecovery(launch.mode, launch.profile) { completion ->
                        val value = RecoveryLaunch.completed(completion)
                        if (value != null) {
                            result.success(value)
                        } else {
                            val code = (completion.exceptionOrNull() as? VaultFailure)?.code
                                ?: VaultFailureCode.NATIVE
                            result.error(
                                "vault_${code.name.lowercase(java.util.Locale.ROOT)}",
                                "Recovery did not complete.",
                                (completion.exceptionOrNull() as? VaultFailure)?.diagnostic?.wire(),
                            )
                        }
                    }
                }
            }
        }
    }

    internal fun presentPhrase(id: String, completion: (Result<Unit>) -> Unit) {
        when {
            !isForeground -> { completion(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))); return }
            custodyFault -> { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
            custodyBusy -> { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        }
        val scope = try { reserveScope(ScopeKind.PHRASE, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        phraseStarting = true
        var presented: AndroidPhraseOverlay? = null
        var reported = false
        var presentationFailure: Result<Unit>? = null
        fun report(result: Result<Unit>) {
            if (!reported) {
                reported = true
                val outcome = presentationFailure ?: result
                finishScope(scope, (outcome.exceptionOrNull() as? VaultFailure)?.code != VaultFailureCode.STORAGE && !nativeVault.hasCleanupFault) { completion(outcome) }
            }
        }
        try {
            scope.committed = true
            lateinit var overlay: AndroidPhraseOverlay
            overlay = AndroidPhraseOverlay(this, id, nativeVault, { isForeground }, idle = idlePreferences) { result ->
                if (phraseOverlay === overlay) phraseOverlay = null
                phraseBack?.close()
                phraseBack = null
                if ((result.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE) phraseFault = true
                report(result)
            }
            presented = overlay
            phraseOverlay = overlay
            overlay.present(findViewById(android.R.id.content))
            if (phraseOverlay === overlay && Build.VERSION.SDK_INT >= 33) phraseBack = RecoveryBack.register(this) { overlay.cancelByUser() }
        } catch (error: Exception) {
            presentationFailure = Result.failure(VaultFailure(AndroidVaultStore.failureCode(error)))
            if (presented != null) presented.close { cleanup ->
                if (cleanup.isFailure) phraseFault = true
                report(if (cleanup.isFailure) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else presentationFailure!!)
            } else {
                phraseOverlay = null
                report(presentationFailure!!)
            }
        } finally { phraseStarting = false }
    }

    internal fun presentPassphrase(id: String, completion: (Result<Unit>) -> Unit) {
        when {
            !isForeground -> { completion(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))); return }
            custodyFault -> { completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
            custodyBusy -> { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        }
        val scope = try { reserveScope(ScopeKind.PASSPHRASE, id) }
            catch (error: Exception) { completion(Result.failure(error)); return }
        var overlay: AndroidPassphraseOverlay? = null
        var reported = false
        fun report(result: Result<Unit>) {
            if (reported) return
            reported = true
            finishScope(scope, verifiedCustodyCleanup(result, nativeVault.hasCleanupFault)) { completion(result) }
        }
        try {
            scope.committed = true
            val created = AndroidPassphraseOverlay(this, id, nativeVault, { isForeground }) { result ->
                if (passphraseOverlay === overlay) passphraseOverlay = null
                report(result)
            }
            overlay = created
            passphraseOverlay = created
            created.present(findViewById(android.R.id.content))
        } catch (error: Exception) {
            passphraseOverlay = null
            overlay?.close { cleanup ->
                report(if (cleanup.isFailure) Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                else Result.failure(VaultFailure(AndroidVaultStore.failureCode(error))))
            } ?: report(Result.failure(VaultFailure(AndroidVaultStore.failureCode(error))))
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        AppAppearance.applyWindowBackground(this)
    }

    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        pendingSetupInterruption = lastNonConfigurationInstance as? RecoverySetupInterruption
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT >= 31) {
            window.setHideOverlayWindows(true)
        }
        window.decorView.filterTouchesWhenObscured = true
        window.decorView.importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        window.decorView.importantForContentCapture = android.view.View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        AppAppearance.applyWindowBackground(this)
        super.onCreate(savedInstanceState)
        ContextCompat.registerReceiver(this, screenOffReceiver, IntentFilter(Intent.ACTION_SCREEN_OFF),
            ContextCompat.RECEIVER_NOT_EXPORTED)
        screenOffReceiverRegistered = true
        // The root journal is reconciled only after a fresh authenticated root read.
        // Never inspect or adopt the former single-seed namespace.
    }

    // FlutterActivity is not an AndroidX dispatcher owner: API 31/32 still use
    // this ingress. API 33+ overlays register and retire priority Back callbacks.
    // GestureBackNavDetector flags this legacy override without checking that split.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (passcodeAttemptBlocksBack()) return
        walletFlow?.let { handleWalletFlowBack(it); return }
        passphraseOverlay?.let { it.close(); return }
        phraseOverlay?.let { it.cancelByUser(); return }
        val overlay = recoveryOverlay
        if (overlay != null) overlay.handleBack() else super.onBackPressed()
    }

    private fun passcodeAttemptBlocksBack(): Boolean {
        val root = findViewById<ViewGroup>(android.R.id.content) ?: return false
        return (0 until root.childCount).any {
            (root.getChildAt(it) as? WalletPasscodeOverlay)?.blocksUserBack == true
        }
    }

    private object RecoveryBack {
        @androidx.annotation.RequiresApi(33)
        fun register(activity: MainActivity, close: () -> Unit): AutoCloseable {
            val callback = android.window.OnBackInvokedCallback {
                if (!activity.passcodeAttemptBlocksBack()) close()
            }
            activity.onBackInvokedDispatcher.registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_OVERLAY, callback)
            return AutoCloseable { activity.onBackInvokedDispatcher.unregisterOnBackInvokedCallback(callback) }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        qrAutoClose.read()
        oneTimeVerification.bootstrap()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .also { accountChannel = it }
            .setMethodCallHandler { call, result ->
                if (ConnectionSettings.handle(this, call, result)) return@setMethodCallHandler
                if (!qrPreferencePolicyReady && call.method in setOf(
                        "startUnifiedScan", "startSigningScan", "startVaultReviewScan", "startVaultMultipleRecipientReviewScan",
                        "startVaultIndependentTransactionBatchReviewScan", "startVaultAddressScan", "revealAccount", "nativeCall")) {
                    result.error("qr_preference_unavailable", "Check the QR setting before trying again.", null)
                    return@setMethodCallHandler
                }
                if (qrPreferenceRequestId != null && call.method !in setOf(
                        "qrAutoCloseRead", "qrAutoCloseSet", "qrAutoCloseCancel", "appVersion")) {
                    result.error("vault_busy", "Finish changing the QR setting first.", null)
                    return@setMethodCallHandler
                }
                if (handleOneTimeVerificationCall(call, result)) return@setMethodCallHandler
                if (!oneTimeVerification.bootstrap() &&
                    (call.method.startsWith("start") || call.method in setOf("revealAccount", "nativeCall"))) {
                    result.error("vault_busy", "Finish the current step before trying again.", null)
                    return@setMethodCallHandler
                }
                if (AppAppearance.handle(this, call, result)) return@setMethodCallHandler
                if (handleWalletAvatar(call, result)) return@setMethodCallHandler
                if (handleQrPreferenceCall(call, result)) return@setMethodCallHandler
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
                if (frozenPreview.hasOwner && call.method in setOf("finishSharedSpend", "approveVaultReview", "approveVaultIndependentTransactionBatchReview")) {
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
                        else presentRetirement(id) { outcome -> outcome.fold(
                            { status ->
                                if (status == VaultRetirementOutcome.REMOVED) {
                                    qrPresentation.revokeAll()
                                    responseDisplayId = null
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
                    "startVaultReviewScan" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        when {
                            id == null -> result.error("invalid_argument", "Invalid review scan.", null)
                            !isForeground -> result.error("vault_inactive", "Review scan is unavailable now.", null)
                            custodyFault -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            custodyBusy || cameraAdmissions.hasOwner -> result.error("vault_busy", "Review scan is unavailable now.", null)
                            ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                                result.error("vault_camera_permission", "Camera permission is required.", null)
                            else -> startReviewScan(id, result)
                        }
                    }
                    "startSigningScan" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        when {
                            id == null -> result.error("invalid_argument", "Invalid signing scan.", null)
                            !isForeground -> result.success(sharedSpendError(id, "inactive"))
                            custodyFault -> result.success(sharedSpendError(id, "storage"))
                            custodyBusy || cameraAdmissions.hasOwner -> result.success(sharedSpendError(id, "busy"))
                            ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                                result.success(sharedSpendError(id, "camera_permission"))
                            else -> startSharedSpend(id, result)
                        }
                    }
                    "finishSharedSpend" -> {
                        val source = call.arguments as? Map<*, *>
                        val id = source?.takeIf { it.keys == setOf("version", "id", "binding") }
                            ?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
                        val binding = source?.get("binding") as? Map<*, *>
                        if (id == null || binding == null) result.error("invalid_argument", "Invalid signing approval.", null)
                        else sharedSpends.finish(id, binding) { completed -> completed.fold(
                            { response ->
                                publishQrWithLifetime(
                                    response.lifetime, SystemClock::elapsedRealtime,
                                    retire = { completion -> sharedSpends.acknowledgeHidden(id, response.displayId) { completion(it.map { Unit }) } },
                                    publish = { lifetime ->
                                        sharedDisplayId = response.displayId
                                        result.success(mapOf(
                                            "version" to 1, "id" to id, "phase" to "response",
                                            "displayId" to response.displayId, "frameCount" to response.frameCount,
                                            "lifetime" to lifetime,
                                        ))
                                    },
                                    failed = { code ->
                                        val deliver = { result.success(sharedSpendError(id, code.name.lowercase(java.util.Locale.ROOT))) }
                                        if (sharedSpends.hasOwner) deliver()
                                        else finishScope(ScopeKind.SHARED_SPEND, id, !sharedSpends.hasCleanupFault && code != VaultFailureCode.STORAGE, deliver)
                                    },
                                )
                            },
                            { failure ->
                                val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
                                result.success(mapOf(
                                    "version" to 1, "kind" to "sharedSpend", "id" to id,
                                    "phase" to "error", "result" to mapOf("code" to code.name.lowercase(java.util.Locale.ROOT)),
                                ))
                            },
                        ) }
                    }
                    "acknowledgeSigningScanHidden" -> {
                        val source = call.arguments as? Map<*, *>
                        val id = source?.takeIf {
                            it.keys == setOf("version", "id") || it.keys == setOf("version", "id", "handle")
                        }?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
                        val rawHandle = source?.get("handle")
                        val handle = rawHandle as? String
                        if (id == null || (rawHandle != null && (handle == null ||
                                !CameraFramePolicy.isValidHandle(handle) || !sharedSpends.ownsUnifiedSpend(id, handle)))) {
                            result.error("invalid_argument", "Invalid hidden acknowledgement.", null)
                        }
                        else if (!sharedSpends.acknowledgeCaptureHidden(id) { reviewed -> reviewed.fold(
                            result::success,
                            { failure ->
                                val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
                                result.error(vaultChannelCode(code),
                                    vaultChannelMessage(code, "The signing request did not complete."), null)
                            },
                        ) }) {
                            result.success(mapOf(
                                "version" to 1, "kind" to "sharedSpend", "id" to id,
                                "phase" to "error", "result" to mapOf("code" to "cancelled"),
                            ))
                        }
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
                        val frame = if (id != null && displayId != null && index != null &&
                            CameraFramePolicy.isValidHandle(displayId)) sharedSpends.frame(id, displayId, index) else null
                        if (frame == null) result.error("invalid_argument", "Invalid response frame.", null)
                        else result.success(mapOf(
                            "version" to 1, "id" to id, "displayId" to displayId,
                            "index" to frame.index, "count" to frame.count,
                            "size" to frame.size, "modules" to frame.modules,
                        ))
                    }
                    "cancelSigningScan" -> {
                        val source = call.arguments as? Map<*, *>
                        val id = source?.takeIf {
                            it.keys == setOf("version", "id") || it.keys == setOf("version", "id", "handle")
                        }?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
                        val rawHandle = source?.get("handle")
                        val handle = rawHandle as? String
                        if (id == null || (rawHandle != null && (handle == null ||
                                !CameraFramePolicy.isValidHandle(handle) || !sharedSpends.ownsUnifiedSpend(id, handle)))) {
                            result.error("invalid_argument", "Invalid signing cancellation.", null)
                        }
                        else {
                            val ownedDisplay = sharedSpends.displayId(id)
                            val cancelled = sharedSpends.cancel(id)
                            if (cancelled && ownedDisplay != null && sharedDisplayId == ownedDisplay) {
                                qrPresentation.revoke(ownedDisplay)
                                sharedDisplayId = null
                            }
                            result.success(mapOf("version" to 1, "id" to id, "status" to if (cancelled) "revoked" else "absent"))
                        }
                    }
                    "acknowledgeSharedSpendHidden" -> {
                        val source = call.arguments as? Map<*, *>
                        val id = source?.takeIf { it.keys == setOf("version", "id", "displayId") }
                            ?.let { VaultReviewScanRequest.parse(mapOf("version" to it["version"], "id" to it["id"])) }
                        val rawDisplay = source?.get("displayId")
                        val displayId = rawDisplay as? String
                        val validDisplay = rawDisplay == null ||
                            (displayId != null && CameraFramePolicy.isValidHandle(displayId))
                        if (id == null || !validDisplay) result.error("invalid_argument", "Invalid signing closure.", null)
                        else if (!sharedSpends.matchesDisplay(id, displayId)) result.success(
                            mapOf("version" to 1, "id" to id, "status" to "absent")
                        )
                        else {
                            val accepted = sharedSpends.acknowledgeHidden(id, displayId) { cleanup ->
                                if (cleanup.isFailure) finishScope(ScopeKind.SHARED_SPEND, id, false) {
                                    result.error("vault_storage", "Signing closure was not confirmed.", null)
                                } else finishScope(ScopeKind.SHARED_SPEND, id, true) {
                                    result.success(mapOf("version" to 1, "id" to id, "status" to if (cleanup.getOrThrow()) "closed" else "absent"))
                                }
                            }
                            check(accepted)
                            if (accepted && displayId != null && sharedDisplayId == displayId) {
                                qrPresentation.revoke(displayId)
                                sharedDisplayId = null
                            }
                        }
                    }
                    "startVaultMultipleRecipientReviewScan" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        when {
                            id == null -> result.error("invalid_argument", "Invalid multiple-recipient review scan.", null)
                            !isForeground -> result.error("vault_inactive", "Review scan is unavailable now.", null)
                            custodyFault -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            custodyBusy || cameraAdmissions.hasOwner -> result.error("vault_busy", "Review scan is unavailable now.", null)
                            ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                                result.error("vault_camera_permission", "Camera permission is required.", null)
                            else -> startReviewScan(id, result, VaultReviewProfile.MULTIPLE_RECIPIENT_V1)
                        }
                    }
                    "startVaultIndependentTransactionBatchReviewScan" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        when {
                            id == null -> result.error("invalid_argument", "Invalid independent batch review scan.", null)
                            !isForeground -> result.error("vault_inactive", "Review scan is unavailable now.", null)
                            custodyFault -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            custodyBusy || cameraAdmissions.hasOwner -> result.error("vault_busy", "Review scan is unavailable now.", null)
                            ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                                result.error("vault_camera_permission", "Camera permission is required.", null)
                            else -> startReviewScan(id, result, VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1)
                        }
                    }
                    "approveVaultReview" -> {
                        val approval = reviewScans.parseTransactionApproval(call.arguments)
                        if (approval == null) result.error("invalid_argument", "Invalid review approval.", null)
                        else reviewScans.approve(approval) { completion ->
                            completion.fold({ display ->
                                val lifetime = reviewScans.responseLifetime(approval.id)?.channelValue(SystemClock.elapsedRealtime())
                                if (lifetime == null) {
                                    reviewScans.cancel(approval.id)
                                    result.error("vault_expired", "Signed response is unavailable. Scan a new request.", null)
                                } else {
                                    responseDisplayId = approval.id
                                    result.success(mapOf("version" to 1, "id" to approval.id, "display" to display, "lifetime" to lifetime))
                                }
                            }, { failure ->
                                val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
                                result.error("vault_${code.name.lowercase(java.util.Locale.ROOT)}", "Signing did not complete. Scan a new request.", null)
                            })
                        }
                    }
                    "approveVaultIndependentTransactionBatchReview" -> {
                        val approval = VaultReviewApproval.parse(
                            call.arguments,
                            VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1,
                        )
                        if (approval == null) result.error("invalid_argument", "Invalid batch review approval.", null)
                        else reviewScans.approve(approval) { completion ->
                            completion.fold({ display ->
                                val lifetime = reviewScans.responseLifetime(approval.id)?.channelValue(SystemClock.elapsedRealtime())
                                if (lifetime == null) {
                                    reviewScans.cancel(approval.id)
                                    result.error("vault_expired", "Signed response is unavailable. Scan a new request.", null)
                                } else {
                                    responseDisplayId = approval.id
                                    result.success(mapOf("version" to 1, "id" to approval.id, "display" to display, "lifetime" to lifetime))
                                }
                            }, { failure ->
                                val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
                                result.error("vault_${code.name.lowercase(java.util.Locale.ROOT)}", "Signing did not complete. Scan a new request.", null)
                            })
                        }
                    }
                    "cancelVaultReviewScan" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid review cancellation.", null)
                        else {
                            qrPresentation.revoke(id)
                            if (responseDisplayId == id) responseDisplayId = null
                            result.success(mapOf("version" to 1, "status" to if (reviewScans.cancel(id)) "revoked" else "absent"))
                        }
                    }
                    "acknowledgeVaultReviewScanHidden" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid hidden acknowledgement.", null)
                        else {
                            qrPresentation.revoke(id)
                            if (responseDisplayId == id) responseDisplayId = null
                            reviewScans.acknowledgeHidden(id) { cleanup ->
                            if (cleanup.isFailure) {
                                val code = (cleanup.exceptionOrNull() as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
                                finishScope(ScopeKind.REVIEW, id, false) {
                                    result.error("vault_${code.name.lowercase(java.util.Locale.ROOT)}", "Private review closure was not confirmed.", null)
                                }
                            }
                            else {
                                if (reviewPrivacyId == id) {
                                    reviewPrivacyId = null
                                    if (addressPrivacyId == null) {
                                        reviewPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
                                        reviewPrivacyCover = null
                                    }
                                }
                                finishScope(ScopeKind.REVIEW, id, true) {
                                    result.success(mapOf("version" to 1, "status" to if (cleanup.getOrThrow()) "closed" else "absent"))
                                }
                            }
                            }
                        }
                    }
                    "revealAccount" -> {
                        val id = AccountReveal.parse(call.arguments)
                        when {
                            id == null -> result.error("invalid_argument", "Invalid account reveal.", null)
                            !isForeground -> result.error("vault_inactive", "Account reveal is unavailable now.", null)
                            custodyFault -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            custodyBusy -> result.error("vault_busy", "Account reveal is unavailable now.", null)
                            else -> revealAccount(id, result)
                        }
                    }
                    "cancelAccountReveal" -> {
                        val id = AccountReveal.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid account cancellation.", null)
                        else if (accountDisplayId == id) {
                            qrPresentation.revoke(id)
                            accountDisplayId = null
                            accountExpiry?.let(accountHandler::removeCallbacks)
                            accountExpiry = null
                            accountPrivacyCover?.let { (it.parent as? ViewGroup)?.removeView(it) }
                            accountPrivacyCover = null
                            finishScope(ScopeKind.ACCOUNT, id, true) { result.success(mapOf("version" to 1, "status" to "closed")) }
                        } else if (accountRevealId != id) result.success(mapOf("version" to 1, "status" to "absent"))
                        else {
                            accountRevealId = null
                            nativeVault.cancel { cleanup ->
                                finishScope(ScopeKind.ACCOUNT, id, cleanup.isSuccess) {
                                    if (cleanup.isFailure) result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                                    else result.success(mapOf("version" to 1, "status" to "closed"))
                                }
                            }
                        }
                    }
                    "launchPhraseView" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid phrase viewing request.", null)
                        else presentPhrase(id) { outcome -> deliverPhraseViewResult(id, outcome, result) }
                    }
                    "cancelPhraseView" -> {
                        val id = VaultReviewScanRequest.parse(call.arguments)
                        val overlay = phraseOverlay
                        if (id == null) result.error("invalid_argument", "Invalid phrase cancellation.", null)
                        else if (overlay == null || overlay.id != id) result.success(mapOf("version" to 1, "id" to id, "status" to "absent"))
                        else overlay.close { cleanup ->
                            if (cleanup.isFailure) result.error("vault_storage", "Phrase closure was not confirmed.", null)
                            else result.success(mapOf("version" to 1, "id" to id, "status" to "closed"))
                        }
                    }
                    "launchPassphraseWallet" -> {
                        val arguments = call.arguments as? Map<*, *>
                        val id = arguments?.get("id") as? String
                        val valid = arguments != null && arguments.size == 2 && arguments["version"] == 1 &&
                            id != null && id.matches(Regex("^[0-9a-f]{64}$"))
                        if (!valid) result.error("invalid_argument", "Invalid passphrase wallet request.", null)
                        else presentPassphrase(checkNotNull(id)) { outcome ->
                            val failure = outcome.exceptionOrNull() as? VaultFailure
                            when {
                                outcome.isSuccess -> result.success(mapOf(
                                    "version" to 1, "id" to id, "status" to "opened",
                                ))
                                failure?.code == VaultFailureCode.CANCELLED -> result.success(mapOf(
                                    "version" to 1, "id" to id, "status" to "cancelled",
                                ))
                                else -> result.error(
                                    vaultChannelCode(failure?.code ?: VaultFailureCode.NATIVE),
                                    "Passphrase wallet did not open.",
                                    null,
                                )
                            }
                        }
                    }
                    "cancelPassphraseWallet" -> {
                        val arguments = call.arguments as? Map<*, *>
                        val id = arguments?.get("id") as? String
                        val valid = arguments != null && arguments.size == 2 && arguments["version"] == 1 &&
                            id != null && id.matches(Regex("^[0-9a-f]{64}$"))
                        val overlay = passphraseOverlay
                        if (!valid) result.error("invalid_argument", "Invalid passphrase wallet cancellation.", null)
                        else if (overlay == null || overlay.id != id) result.success(mapOf(
                            "version" to 1, "id" to id, "status" to "absent",
                        ))
                        else overlay.close { cleanup ->
                            if (cleanup.isFailure) result.error("vault_storage", "Passphrase wallet closure was not confirmed.", null)
                            else result.success(mapOf("version" to 1, "id" to id, "status" to "closed"))
                        }
                    }
                    "passphraseWalletStatus" -> {
                        val arguments = call.arguments as? Map<*, *>
                        if (arguments == null || arguments.size != 1 || arguments["version"] != 1) {
                            result.error("invalid_argument", "Invalid passphrase wallet status request.", null)
                        } else {
                            val kind = rustAdmission.transition { nativeVault.passphraseContextKind() }
                            result.success(mapOf(
                                "version" to 1,
                                "kind" to when (kind) {
                                    AndroidPassphraseContextKind.BASE -> "base"
                                    AndroidPassphraseContextKind.PASSPHRASE -> "passphrase"
                                    AndroidPassphraseContextKind.UNAVAILABLE -> "unavailable"
                                },
                            ))
                        }
                    }
                    "closePassphraseWallet" -> {
                        val arguments = call.arguments as? Map<*, *>
                        val id = arguments?.get("id") as? String
                        val valid = arguments != null && arguments.size == 2 && arguments["version"] == 1 &&
                            id != null && id.matches(Regex("^[0-9a-f]{64}$"))
                        if (!valid) {
                            result.error("invalid_argument", "Invalid passphrase wallet close request.", null)
                        } else if (!isForeground) {
                            result.error("vault_inactive", "Passphrase wallet closure is unavailable now.", null)
                        } else {
                            fun closeSelected() {
                                val scope = try { reserveScope(ScopeKind.PASSPHRASE, checkNotNull(id)) }
                                catch (error: Exception) {
                                    result.error(
                                        vaultChannelCode(AndroidVaultStore.failureCode(error)),
                                        "Passphrase wallet closure is unavailable now.",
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
                                            "Passphrase wallet closure was not confirmed.",
                                            null,
                                        ) else result.success(mapOf(
                                            "version" to 1,
                                            "id" to id,
                                            "status" to if (outcome.getOrThrow()) "closed" else "absent",
                                        ))
                                    }
                                }
                            }
                            val overlay = passphraseOverlay
                            if (overlay != null && overlay.id == id) overlay.close { cleanup ->
                                if (cleanup.isFailure) result.error(
                                    "vault_storage", "Passphrase wallet closure was not confirmed.", null,
                                ) else closeSelected()
                            } else closeSelected()
                        }
                    }
                    "launchRecovery" -> {
                        handleRecoveryLaunch(call.arguments, result)
                    }
                    "networkState" -> {
                        if (call.arguments != null) result.error("invalid_argument", "Network inspection takes no arguments.", null)
                        else try { result.success(runtimeNetworkState()) }
                        catch (_: Exception) { result.error("vault_native", "Network could not be checked.", null) }
                    }
                    "networkSwitch" -> {
                        val args = call.arguments as? Map<*, *>
                        val target = (args?.get("target") as? Int)?.let { runCatching { VaultNetwork.fromWire(it) }.getOrNull() }
                        val session = PresentationRequest.session(args, setOf("version", "target", "session"))
                        val sessionBytes = session?.let(PresentationRequest::sessionBytes)
                        if (args == null || target == null || sessionBytes == null || target == VaultNetwork.selected()) {
                            result.error("invalid_argument", "Invalid network selection.", null)
                        } else switchNetwork(target, sessionBytes, result)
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
                    "notePresentationActivity" -> {
                        notePresentationActivity(call.arguments, isForeground, idlePreferences, result)
                    }
                    "vaultSetupMetadataRead" -> {
                        if (!PresentationRequest.read(call.arguments)) result.error("invalid_argument", "Invalid setup metadata read.", null)
                        else readSetupMetadata(result)
                    }
                    "vaultPresentationWrite" -> {
                        val request = PresentationRequest.slotWrite(call.arguments)
                        if (request == null) result.error("invalid_argument", "Invalid account name.", null)
                        else writePresentation(request.first, request.second, result)
                    }
                    "beginQrPresentation" -> {
                        val request = PresentationRequest.beginQr(call.arguments)
                        when {
                            request == null -> result.error("invalid_argument", "Invalid QR presentation request.", null)
                            !isForeground -> result.error("vault_inactive", "QR presentation is unavailable now.", null)
                            !qrPresentation.begin(request.first, request.second, accountDisplayId) { id ->
                                id == accountDisplayId || id == responseDisplayId || id == sharedDisplayId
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
                                    else if (inventory.state == VaultInventoryState.LOCKED) {
                                        pendingSetupInterruption = null
                                        result.success(inventory.wire())
                                    } else result.success(inventoryWithSetupInterruption(inventory))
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
                        if(!PresentationRequest.read(call.arguments))result.error("invalid_argument","Invalid wallet lock request.",null)
                        else if(!isForeground||custodyBusy||custodyFault)result.error("vault_busy","Wallet lock is unavailable now.",null)
                        else {
                            probeExecutor.execute {
                                val outcome=runCatching{
                                    val deadline=android.os.SystemClock.elapsedRealtime()+120_000
                                    var locked=WalletNative.lock()
                                    while(!locked&&android.os.SystemClock.elapsedRealtime()<deadline){Thread.sleep(10);locked=WalletNative.lock()}
                                    if(!locked)throw VaultFailure(VaultFailureCode.STORAGE)
                                }
                                runOnUiThread{outcome.fold({AndroidViewingBootstrapState.removed();result.success(mapOf("version" to 1,"status" to "locked"))},{AndroidViewingBootstrapState.invalidated();result.error("vault_storage","Wallet lock did not complete.",null)})}
                            }
                        }
                    }
                    "launchVaultPasscodeChange" -> {
                        val id=VaultReviewScanRequest.parse(call.arguments)
                        if(id==null)result.error("invalid_argument","Invalid passcode change request.",null)
                        else presentWalletAction(3,id){outcome->outcome.fold({result.success(mapOf("version" to 1,"id" to id,"status" to "changed"))},{result.error(vaultChannelCode((it as? VaultFailure)?.code?:VaultFailureCode.NATIVE),"Passcode change did not complete.",null)})}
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

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val obscured =
            event.flags and
                (MotionEvent.FLAG_WINDOW_IS_OBSCURED or
                    MotionEvent.FLAG_WINDOW_IS_PARTIALLY_OBSCURED) != 0
        return if (obscured) false else super.dispatchTouchEvent(event)
    }

    private fun revealAccount(id: String, result: MethodChannel.Result) {
        val scope = try { reserveScope(ScopeKind.ACCOUNT, id) }
            catch (error: Exception) {
                result.error("vault_${AndroidVaultStore.failureCode(error).name.lowercase(java.util.Locale.ROOT)}", "Account reveal is unavailable now.", null)
                return
            }
        scope.committed = true
        accountRevealId = id
        fun failed(code: VaultFailureCode) {
            if (accountRevealId == id) accountRevealId = null
            finishScope(scope, code != VaultFailureCode.STORAGE && !nativeVault.hasCleanupFault) {
                result.error("vault_${code.name.lowercase(java.util.Locale.ROOT)}", "Account reveal did not complete.", null)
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
        nativeVault.exportAccount(id) { completion ->
            val failure = completion.exceptionOrNull()
            if (failure != null) { failed((failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE); return@exportAccount }
            if (accountRevealId != id) { failed(VaultFailureCode.CANCELLED); return@exportAccount }
            val accepted = completion.getOrThrow()
            val lifetime = accepted.second
            val display = runCatching {
                if (!isForeground) throw VaultFailure(VaultFailureCode.CANCELLED)
                lifetime.failure(SystemClock.elapsedRealtime())?.let { throw VaultFailure(it) }
                accepted.first ?: throw VaultFailure(VaultFailureCode.NATIVE)
            }
            if (display.isFailure) {
                nativeVault.cancel { cleanup -> failed(if (cleanup.isFailure) VaultFailureCode.STORAGE else (display.exceptionOrNull() as? VaultFailure)?.code ?: VaultFailureCode.NATIVE) }
                return@exportAccount
            }
            publishAccountDisplayAfterRetirement(
                nativeDisplay = display.getOrThrow(),
                id = id,
                lifetime = lifetime,
                discardResponse = nativeVault::discardResponse,
                deliveryFailure = {
                    when {
                        accountRevealId != id || !isForeground -> VaultFailureCode.CANCELLED
                        lifetime.failure(SystemClock.elapsedRealtime()) != null -> VaultFailureCode.EXPIRED
                        else -> null
                    }
                },
                result = result,
                beforePublish = {
                    accountRevealId = null
                    accountDisplayId = id
                    if (lifetime is AndroidQrLifetime.Timed) expireAccountDisplay(id, lifetime.deadline)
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
        frozenPreview.clearAll()
        if (accountPrivacyCover != null) return
        val parent = findViewById<ViewGroup>(android.R.id.content)
        val cover = nativeVizorPrivacyCover(this)
        parent.addView(cover, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        accountPrivacyCover = cover
        addNativeVizorCoverMark(cover)
    }

    private fun coverReviewDisplay() {
        frozenPreview.clearAll()
        if (reviewPrivacyCover != null) return
        val parent = findViewById<ViewGroup>(android.R.id.content)
        val cover = nativeVizorPrivacyCover(this)
        parent.addView(cover, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        reviewPrivacyCover = cover
        addNativeVizorCoverMark(cover)
    }

    private fun expireAccountDisplay(id: String, deadline: Long) {
        val expiry = Runnable {
            if (accountDisplayId == id) {
                qrPresentation.revoke(id)
                coverAccountDisplay()
                accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to "account", "id" to id))
            }
        }
        accountExpiry = expiry
        accountHandler.postDelayed(expiry, (deadline - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(0))
    }

    override fun onResume() {
        super.onResume()
        if (!screenIsInteractive()) cancelCredentialForScreenOff()
        isForeground = true
        retryWalletLockOnForeground()
        nativeVault.resume()
        val cameraPermissionReturn = cameraPermission.resumeFromSystemPrompt()
        // Inactivity discards every review, camera and key-access intent.
        if (!cameraPermissionReturn && !custodyBusy) resetNativeSession()
    }

    private fun interruptScanOwners(preserveShared: Boolean = false) {
        val passive = unifiedScans.passiveSelection(nativeScope?.id.orEmpty())
        unifiedScans.interrupt()
        if (!passive) {
            if (!preserveShared) sharedSpends.interrupt()
            addressScans.interrupt()
        }
    }

    override fun onPause() {
        frozenPreview.clearAll()
        isForeground = false
        if (!screenIsInteractive()) cancelCredentialForScreenOff()
        val cameraPermissionTransition = cameraPermission.pauseForSystemPrompt()
        if (!cameraPermissionTransition) cameraPermission.background()
        if (shouldLockWalletForLifecycle(cameraPermissionTransition)) {
            vaultInspectEpoch += 1
            lockWalletForLifecycle()
            walletFlow?.close()
        }
        qrPresentation.revokeAll()
        val ownedReview = reviewScans.hasOwner || reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault || reviewPrivacyId != null || addressScans.hasOwner || addressScans.hasCleanupFault || addressPrivacyId != null || phraseOverlay != null || passphraseOverlay != null || phraseStarting || phraseFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault
        reviewScans.interrupt()
        interruptScanOwners()
        accountDisplayId?.let { id ->
            coverAccountDisplay()
            accountChannel?.invokeMethod("privacyRevoked", mapOf("version" to 1, "kind" to "account", "id" to id))
        }
        recoveryOverlay?.interrupt()
        phraseOverlay?.interrupt()
        passphraseOverlay?.close()
        val preserveNativeVault = cameraPermissionTransition
        if (!preserveNativeVault) nativeVault.pause()
        cameraAdmissions.invalidate()?.invoke()
        if (!ownedReview && !preserveNativeVault) resetNativeSession()
        super.onPause()
    }

    override fun onStop() {
        frozenPreview.clearAll()
        isForeground = false
        if (!screenIsInteractive()) cancelCredentialForScreenOff()
        if (shouldLockWalletForLifecycle(cameraPermissionTransition = false)) {
            lockWalletForLifecycle()
            walletFlow?.close()
        }
        qrPresentation.revokeAll()
        val ownedReview = reviewScans.hasOwner || reviewScans.hasCleanupFault || sharedSpends.hasOwner || sharedSpends.hasCleanupFault || reviewPrivacyId != null || addressScans.hasOwner || addressScans.hasCleanupFault || addressPrivacyId != null || phraseOverlay != null || passphraseOverlay != null || phraseStarting || phraseFault || unifiedScans.hasOwner || unifiedScans.hasCleanupFault
        reviewScans.interrupt()
        interruptScanOwners()
        if (accountDisplayId != null) coverAccountDisplay()
        recoveryOverlay?.interrupt()
        phraseOverlay?.interrupt()
        passphraseOverlay?.close()
        nativeVault.stop()
        cameraPermission.background()
        cameraAdmissions.invalidate()?.invoke()
        if (!ownedReview) resetNativeSession()
        super.onStop()
    }

    override fun onUserLeaveHint() {
        if (cameraPermission.consumeExpectedUserLeaveHint()) {
            super.onUserLeaveHint()
            return
        }
        isForeground = false
        cameraPermission.background()
        vaultInspectEpoch += 1
        frozenPreview.clearAll()
        qrPreferenceEpoch += 1
        qrAutoClose.cancelAll()
        nativeVault.retireForInactivity()
        lockWalletForLifecycle();walletFlow?.close()
        super.onUserLeaveHint()
    }

    override fun onDestroy() {
        isForeground = false
        vaultInspectEpoch += 1
        frozenPreview.clearAll()
        if (screenOffReceiverRegistered) {
            unregisterReceiver(screenOffReceiver)
            screenOffReceiverRegistered = false
        }
        qrPreferenceEpoch += 1
        qrAutoClose.cancelAll()
        lockWalletForLifecycle();walletFlow?.close()
        qrPresentation.revokeAll()
        accountExpiry?.let(accountHandler::removeCallbacks)
        accountExpiry = null
        recoveryOverlay?.interrupt()
        if (!isChangingConfigurations) pendingSetupInterruption = null
        phraseOverlay?.interrupt()
        passphraseOverlay?.close()
        reviewScans.interrupt()
        interruptScanOwners()
        nativeVault.stop()
        cameraPermission.destroy()
        cameraAdmissions.invalidate()?.invoke()
        nativeScope?.let { scope ->
            if (scope.committed) scope.owner.abandon() else scope.owner.close()
            if (nativeScope === scope) nativeScope = null
        }
        shutdownLifecycleLockOwner()
        super.onDestroy()
    }

    private fun qrPreferenceResponse(value: QrAutoClosePolicyPublication): Map<String, Any> = mapOf(
        "version" to 1, "enabled" to value.enabled, "revision" to value.revision,
        "retryRequired" to value.retryRequired,
    )

    private fun handleOneTimeVerificationCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("oneTimeAddressVerificationRead", "oneTimeAddressVerificationSet")) return false
        val fields = call.arguments as? Map<*, *>
        val read = call.method == "oneTimeAddressVerificationRead"
        if (fields == null || fields["version"] !is Int || fields["version"] != 1 ||
            fields.keys != (if (read) setOf("version") else setOf("version", "enabled")) ||
            (!read && fields["enabled"] !is Boolean)) {
            result.error("invalid_argument", "Invalid experimental setting request.", null)
            return true
        }
        try {
            val enabled = if (read) oneTimeVerification.read()
                else oneTimeVerification.set(fields["enabled"] as Boolean)
            result.success(mapOf("version" to 1, "enabled" to enabled))
        } catch (failure: VaultFailure) {
            result.error(vaultChannelCode(failure.code), "Check the experimental setting before trying again.", null)
        }
        return true
    }

    private fun handleQrPreferenceCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "qrAutoCloseRead" -> {
                if (PresentationRequest.read(call.arguments)) result.success(qrPreferenceResponse(qrAutoClose.read()))
                else result.error("invalid_argument", "Invalid QR setting read.", null)
            }
            "qrAutoCloseSet" -> {
                val fields = call.arguments as? Map<*, *>
                val id = fields?.get("id") as? String
                val enabled = fields?.get("enabled") as? Boolean
                val revision = fields?.get("expectedRevision").let { value ->
                    when (value) { is Int -> value.toLong(); is Long -> value; else -> null }
                }
                if (fields?.keys != setOf("version", "id", "enabled", "expectedRevision") ||
                    fields["version"] != 1 || id == null || !id.matches(Regex("^[0-9a-f]{64}$")) ||
                    enabled == null || revision == null || revision < 0 || !isForeground ||
                    (qrPreferenceRequestId != null && qrPreferenceRequestId != id) ||
                    cameraAdmissions.hasOwner || nativeVault.isBusy || recoveryOverlay != null ||
                    phraseOverlay != null || passphraseOverlay != null || accountDisplayId != null ||
                    sharedDisplayId != null || responseDisplayId != null) {
                    result.error("qr_preference_unavailable", "The QR setting is unavailable now.", null)
                } else {
                    qrPreferenceRequestId = id
                    qrAutoClose.set(id, enabled, revision, qrPreferenceEpoch) { outcome ->
                        if (qrPreferenceRequestId == id) qrPreferenceRequestId = null
                        result.success(qrPreferenceResponse(outcome.publication) + mapOf(
                            "id" to id, "outcome" to outcome.outcome.name.lowercase(java.util.Locale.ROOT),
                        ))
                    }
                }
            }
            "qrAutoCloseCancel" -> {
                val id = VaultReviewScanRequest.parse(call.arguments)
                if (id == null) result.error("invalid_argument", "Invalid QR setting cancellation.", null)
                else result.success(mapOf("version" to 1, "status" to qrAutoClose.cancel(id).name.lowercase(java.util.Locale.ROOT)))
            }
            else -> return false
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
        if (op !in setOf("scanframe", "review", "cancel", "reset")) return INVALID_INPUT
        if (!isForeground) return SESSION_INACTIVE
        if (custodyFault) return NATIVE_UNAVAILABLE
        if (custodyBusy || nativeScope?.kind?.let { it != ScopeKind.GENERIC } == true) return SESSION_PENDING
        val existing = nativeScope
        if (existing == null && op !in setOf("open", "scanbegin", "reset", "displayaccount")) return SESSION_INACTIVE
        val scope = existing ?: try { reserveScope(ScopeKind.GENERIC, java.util.UUID.randomUUID().toString()) }
            catch (_: Exception) { return SESSION_PENDING }
        return try {
            scope.owner.acquireUse().use {
                rustAdmission.dispatch(rustAdmission.ticket()) {
                    if (!isForeground || nativeScope !== scope || !scope.owner.isCurrent) return@dispatch SESSION_INACTIVE
                    scope.committed = true
                    val response = NativeBridge.call(payload).takeIf { it.size <= MAX_NATIVE_BYTES } ?: INTERNAL_ERROR
                    observeNativeCall(payload, response)
                    val ok = response.decodeJsonOrNull()?.optBoolean("ok", false) == true
                    // Cancellation releases only an accepted exact-handle operation.
                    // A malformed or stale cancel keeps this root until reset.
                    if (ok && op in setOf("reset", "cancel")) finishScope(scope, true)
                    else if (existing == null && (op == "displayaccount" || !ok)) {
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
    private fun readPresentation(result:MethodChannel.Result) {
        if(!isForeground||custodyFault||custodyBusy){result.error("vault_inactive","Account name is unavailable now.",null);return}
        try {
            val selected=WalletPresentation.readForContext(nativeVault.passphraseContextKind())
            result.success(mapOf("version" to 2,"network" to presentationNetwork(),"accountName" to selected?.name,"session" to selected?.session))
        }catch(_:Exception){result.error("vault_storage","Account name could not be read.",null)}
    }
    private fun writeSlotPresentation(name:String,avatar:Int,session:String,result:MethodChannel.Result,avatarResult:Boolean=false) {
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
                else try{val stored=WalletPresentation.read();result.success(mapOf("version" to 2,"network" to presentationNetwork(),"session" to stored.session,(if(avatarResult)"avatar" else "accountName") to (if(avatarResult)stored.avatarId else stored.name)))}
                catch(_:Exception){result.error("vault_storage","Account settings could not be read.",null)}
            }
        }}finally{bytes.fill(0);expectedSession.fill(0)}
    }
    private fun writePresentation(name:String,session:String,result:MethodChannel.Result) {
        try{writeSlotPresentation(name,WalletPresentation.read().avatar,session,result)}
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
    private fun readSetupMetadata(result:MethodChannel.Result) {
        if(!isForeground||custodyFault||custodyBusy){result.error("vault_inactive","Setup metadata is unavailable now.",null);return}
        try {
            val metadata=WalletPresentation.readForContext(nativeVault.passphraseContextKind())
            val session = metadata?.copySessionBytes()
            val effectiveHeight = try { session?.let(WalletPresentation::previewEffectiveHeight) }
            finally { session?.fill(0) }
            result.success(mapOf(
                "version" to 2,
                "network" to presentationNetwork(),
                "origin" to when(metadata?.origin){1->"created";2->"restored";else->null},
                "month" to metadata?.month,
                "startKind" to when(metadata?.walletStart){
                    WalletStartChoice.None -> "none"
                    is WalletStartChoice.Month -> "month"
                    is WalletStartChoice.Height -> "height"
                    null -> null
                },
                "startValue" to metadata?.walletStart?.value?.takeUnless { metadata.walletStart is WalletStartChoice.None },
                "effectiveHeight" to effectiveHeight,
                "session" to metadata?.session,
            ))
        }catch(_:Exception){result.error("vault_storage","Setup metadata could not be read.",null)}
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
            reviewScans.hasCleanupFault || sharedSpends.hasCleanupFault || unifiedScans.hasCleanupFault || addressScans.hasCleanupFault ||
            reviewPrivacyId != null || unifiedPrivacyId != null || addressPrivacyId != null ||
            reviewPrivacyCover != null || accountPrivacyCover != null || walletEntryPrivacyCover != null) return null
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
            CameraPurpose.REQUEST_REVIEW -> reviewScans.cancelHandle(admission.handle)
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

    private fun joinCaptureCancellation(id: String, handle: String?,
        nativeCleanup: (ScanCaptureRecord?, (Result<Boolean>) -> Unit) -> Unit, completion: (Result<Boolean>) -> Unit) {
        val scope = nativeScope
        val record = currentCapture?.takeIf { it.source.id == id && it.source.rootGeneration == scope?.captureRootGeneration &&
            (handle == null || it.selectedBinding?.handle == handle || it.source.admission.purpose == CameraPurpose.SHARED_SPEND && it.source.handle == handle) }
        if (record == null) { nativeCleanup(null, completion); return }
        var captureResult: Result<Unit>? = null
        var nativeResult: Result<Boolean>? = null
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

    internal fun cameraLifetime(admission: CameraAdmission): AndroidQrLifetime? = when (admission.purpose) {
        CameraPurpose.UNIFIED -> unifiedScans.cameraLifetime(admission.handle)
        CameraPurpose.SHARED_SPEND -> sharedSpends.cameraLifetime(admission.handle)
        CameraPurpose.RECEIVE_ADDRESS -> addressScans.cameraLifetime(admission.handle)
        CameraPurpose.REQUEST_REVIEW -> reviewScans.cameraLifetime(admission.handle)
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
        isForeground && !custodyUnavailable && !reviewScans.hasCleanupFault && !sharedSpends.hasCleanupFault && reviewPrivacyId == null &&
            !unifiedScans.hasCleanupFault && unifiedPrivacyId == null && (!unifiedScans.hasOwner || unifiedScans.allowsCamera(handle)) &&
            !addressScans.hasCleanupFault && addressPrivacyId == null &&
            (!reviewScans.hasOwner || reviewScans.allowsCamera(handle)) &&
            (!sharedSpends.hasOwner || sharedSpends.allowsCamera(handle)) &&
            (!addressScans.hasOwner || addressScans.allowsCamera(handle))

    internal fun dispatchCameraFrame(admission: CameraAdmission, payload: ByteArray): ByteArray? {
        if (admission.purpose !in setOf(CameraPurpose.REQUEST_REVIEW, CameraPurpose.SHARED_SPEND) ||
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
                { error -> JSONObject()
                    .put("ok", false)
                    .put("handle", admission.handle)
                    .put("error", ((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT))
                    .toString().encodeToByteArray() },
            )
        }
        val owner = nativeScope?.owner ?: return null
        val use = runCatching { owner.acquireUse() }.getOrNull() ?: return null
        val ticket = rustAdmission.ticket()
        val response = try {
            use.use { rustAdmission.dispatch(ticket) {
                if (!isCameraActive(admission)) return@dispatch null
                NativeBridge.call(payload).takeIf { it.size <= MAX_CAMERA_RESULT_BYTES }
                    ?: CAMERA_NATIVE_ERROR
            } }
        } catch (_: Throwable) { CAMERA_NATIVE_ERROR }
        return response?.takeIf { rustAdmission.isCurrent(ticket) && isCameraActive(admission) }
    }

    internal fun completeCamera(admission: CameraAdmission, response: ByteArray): Boolean = rustAdmission.transition {
        if (admission.purpose != CameraPurpose.REQUEST_REVIEW || !isForeground || !cameraAdmissions.isActive(admission)) false
        else if (reviewScans.hasOwner) {
            val value = response.takeIf { it.size <= MAX_CAMERA_RESULT_BYTES }?.decodeJsonOrNull()
            val fields = value?.keys()?.asSequence()?.associateWith { key ->
                val item = value.get(key)
                if (key == "review" && item is JSONObject) item.keys().asSequence().associateWith { item.get(it) } else item
            }
            val profile = reviewScans.profileForHandle(admission.handle)
            val binding = if (profile == null) null else fields?.let {
                VaultReviewBinding.fromCompleted(it, admission.handle, profile)
            }
            if (binding == null) { reviewScans.cancelHandle(admission.handle); false }
            else reviewScans.completeReview(admission.handle, binding) { cameraAdmissions.completeIntake(admission) }
        }
        else cameraAllowed(admission.handle) && cameraAdmissions.completeIntake(admission)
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
        admission.purpose == CameraPurpose.SHARED_SPEND && isForeground && !custodyUnavailable &&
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
        if (reviewScans.ownsHandle(admission.handle)) { reviewScans.cancelHandle(admission.handle); return }
        if (sharedSpends.cancelHandle(admission.handle)) return
        if (addressScans.ownsHandle(admission.handle)) { addressScans.cancelHandle(admission.handle); return }
        runCatching {
            rustAdmission.dispatch(rustAdmission.ticket()) { NativeBridge.call(
                JSONObject()
                    .put("op", "cancel")
                    .put("handle", admission.handle)
                    .toString()
                    .toByteArray(Charsets.UTF_8),
            ) }
        }
        cameraAdmissions.clearHandle(admission.handle)?.invoke()
    }

    internal fun releaseCamera(admission: CameraAdmission) {
        if (cameraAdmissions.release(admission)) {
            frozenPreview.cameraDisposed(admission)
            if (reviewScans.ownsHandle(admission.handle)) reviewScans.cancelHandle(admission.handle)
            if (admission.purpose == CameraPurpose.SHARED_SPEND) sharedSpends.cancelHandle(admission.handle)
            if (addressScans.ownsHandle(admission.handle)) addressScans.cancelHandle(admission.handle)
        }
    }

    private fun observeNativeCall(payload: ByteArray, response: ByteArray) {
        val requestJson = payload.decodeJsonOrNull() ?: return
        val responseJson = response.decodeJsonOrNull() ?: return
        if (!responseJson.optBoolean("ok", false)) return
        when (requestJson.optString("op")) {
            "scanbegin" -> {
                val handle = responseJson.optString("handle")
                cameraAdmissions.beginScan(handle, CameraPurpose.REQUEST_REVIEW)
            }
            "cancel" -> {
                val handle = requestJson.optString("handle")
                cameraAdmissions.clearHandle(handle)?.invoke()
            }
            "reset", "open" -> cameraAdmissions.invalidate()?.invoke()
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
                    result.success(VaultInspectContract.observed(inventory))
                    return@runOnUiThread
                }
                val nativeEntry = checkNotNull(readiness)
                when (nativeEntry.first) {
                    VaultInspectContract.NativeEntry.OPENED -> {
                        result.success(VaultInspectContract.opened(inventory))
                        return@runOnUiThread
                    }
                    VaultInspectContract.NativeEntry.UNAVAILABLE -> {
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
            AndroidWalletLockAdmission.process.isDraining(),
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
        presentWalletAction(1) { outcome ->
            if (!isForeground || requestEpoch != vaultInspectEpoch) {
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
                        if (!isForeground || requestEpoch != vaultInspectEpoch || custodyBusy ||
                            !rustAdmission.isCurrent(refreshedTicket) || refreshedStorageTicket == null ||
                            !AndroidVaultStorageGate.process.isObservationCurrent(refreshedStorageTicket)) {
                            result.error("vault_inactive", "Vault inspection was interrupted.", null)
                        } else if (refreshed.state != VaultInventoryState.LOCKED ||
                            refreshedEntry != VaultInspectContract.NativeEntry.OPENED) {
                            result.error("vault_unavailable", "Vault inspection did not complete.", null)
                        } else result.success(VaultInspectContract.opened(refreshed))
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
        val oneTimeVerificationProcessState = OneTimeAddressVerificationSettings.State()
        const val CHANNEL_NAME = "com.chainapsis.seal/native"
        const val CAMERA_CHANNEL_NAME = "com.chainapsis.seal/camera"
        const val CAMERA_VIEW_TYPE = "com.chainapsis.seal/qr-camera"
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
