package com.keplr.vizor.vault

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

    internal enum class ScopeKind { WALLET, NETWORK, RECOVERY, PHRASE, PASSPHRASE, ACCOUNT, SHARED_SPEND, ADDRESS, UNIFIED, GENERIC }
    internal class NativeScope(var kind: ScopeKind, var id: String, val owner: AndroidVaultStorageGate.Owner,
        val captureRootGeneration: Long) {
        var committed = false
        var pendingFinish: Boolean? = null
        var credential: CredentialOperationOwner? = null
    }
    internal var sessionPresentationDriver: SessionPresentationDriver = RustSessionPresentationDriver
    @Volatile private var nativeScope: NativeScope? = null
    private fun reserveScope(kind: ScopeKind, id: String, preserveSetupInterruption: Boolean = false): NativeScope =
        walletSession.reserveScope(kind, id, preserveSetupInterruption)

    private fun bindScopeWork(scope: NativeScope, workKind: Int): PrivateWorkRegistration? =
        walletSession.bindScopeWork(scope, workKind)

    private fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit = {}) =
        walletSession.finishScope(scope, verified, delivery)

    private fun finishScope(kind: ScopeKind, id: String, verified: Boolean, delivery: () -> Unit) =
        walletSession.finishScope(kind, id, verified, delivery)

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
                !cameraAdmissions.hasOwner && scanSession.sharedDisplayId == null },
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
    // Read the current Activity fields even in callbacks delivered after a transition.
    private val walletSession = ActivityWalletSession(this)

    private class ActivityWalletSession(activity: MainActivity) : AndroidWalletSession(activity) {
        override var nativeScope: NativeScope? by activity::nativeScope
        override var pendingSetupInterruption: RecoverySetupInterruption? by activity::pendingSetupInterruption
        override val setupScope: NativeScope? get() = activity.setupScope
        override val accountChannel: MethodChannel? get() = activity.accountChannel
        override val probeExecutor: java.util.concurrent.ExecutorService get() = activity.probeExecutor
        override var sessionLockTask: SessionSelection.Lease? by activity::sessionLockTask
        override var lifecycleLockForegroundRetryPending: Boolean by activity::lifecycleLockForegroundRetryPending
        override val requestKeepAwake: AndroidRequestKeepAwakeController get() = activity.requestKeepAwake
        override val qrPresentation: QrPresentationController get() = activity.qrPresentation
        override val privateWorkEffects: PrivateWorkEffects get() = activity.privateWorkEffects
        override val recoveryOwner: AndroidRecoveryOwner? get() = activity.recoveryOwner
        override var walletFlow: AndroidWalletFlow? by activity::walletFlow
        override var walletFlowId: String? by activity::walletFlowId
        override var walletFlowKind: Int? by activity::walletFlowKind
        override var biometricConfiguration: BiometricConfigurationOwner<NativeScope>? by activity::biometricConfiguration
        override var vaultInspectEpoch: Long by activity::vaultInspectEpoch
        override val wordDisplay: WordDisplayOwner? get() = activity.wordDisplay
        override val extraWordInput: ExtraWordInputOwner? get() = activity.extraWordInput
        override val phraseStarting: Boolean get() = activity.phraseStarting
        override val recoveryStarting: Boolean get() = activity.recoveryStarting
        override var recoveryFault: Boolean by activity::recoveryFault
        override var accountRevealId: String? by activity::accountRevealId
        override var accountObservation: AccountRevealObservationOwner? by activity::accountObservation
        override var accountDisplayId: String? by activity::accountDisplayId
        override val accountHandler: android.os.Handler get() = activity.accountHandler
        override val biometricFlow: BiometricConfigurationFlow<NativeScope> get() = activity.biometricFlow
        override val custodyFault: Boolean get() = activity.custodyFault
        override val custodyBusy: Boolean get() = activity.custodyBusy
        override val isForeground: Boolean get() = activity.isForeground
        override val cameraPermission: AndroidCameraPermissionGate get() = activity.cameraPermission
        override var retiredPasscodeChangeId: String? by activity::retiredPasscodeChangeId
        override val setupFlow: SetupFlowOwner? get() = activity.setupFlow
        override val setupBeginPending: Boolean get() = activity.setupBeginPending
        override val credentialFlutterEngine: FlutterEngine? get() = activity.credentialFlutterEngine
        override val credentialOperations: CredentialOperationRegistry? get() = activity.credentialOperations
        override val credentialOperationChannel: CredentialOperationChannel? get() = activity.credentialOperationChannel
        override val launchDrawHold: LaunchDrawHold? get() = activity.launchDrawHold
        override var launchInventoryObserved: Boolean by activity::launchInventoryObserved
        override val appPrivacyCover: AppPrivacyCover get() = activity.appPrivacyCover
        override val walletSettings: WalletSettingsChannel get() = activity.walletSettings
        override fun retirePrivateForInactivity(preserveNativeVault: Boolean, stopped: Boolean) =
            activity.retirePrivateForInactivity(preserveNativeVault, stopped)
        override fun coverReviewDisplay() =
            activity.coverReviewDisplay()
        override fun cancelBiometricConfigurationForLifecycle() =
            activity.cancelBiometricConfigurationForLifecycle()
        override fun randomPrivateId() =
            activity.randomPrivateId()
    }

    private fun showWalletLockFailureGuidance() =
        walletSession.showWalletLockFailureGuidance()

    private fun sessionDeliveryDidFail() =
        walletSession.sessionDeliveryDidFail()

    private fun publishSessionState(): Boolean =
        walletSession.publishSessionState()

    private fun publishSessionRetirement(publicFramePainted: Boolean = false) =
        walletSession.publishSessionRetirement(publicFramePainted)

    private fun retryWalletLockOnForeground() =
        walletSession.retryWalletLockOnForeground()

    private fun shutdownLifecycleLockOwner() =
        walletSession.shutdownLifecycleLockOwner()

    private fun lockWalletForLifecycle() =
        walletSession.lockWalletForLifecycle()

    private fun registeredLockResources(): Boolean =
        walletSession.registeredLockResources()

    private fun lockWalletExplicitly(result: MethodChannel.Result, publicFramePainted: Boolean = false) =
        walletSession.lockWalletExplicitly(result, publicFramePainted)

    private fun runtimeNetworkState(): Map<String, Any> =
        walletSession.runtimeNetworkState()

    internal fun switchNetwork(target: VaultNetwork, expectedSession: ByteArray, result: MethodChannel.Result) =
        walletSession.switchNetwork(target, expectedSession, result)

    private fun presentWalletAction(kind: Int, id: String = randomPrivateId(),
        admission: CredentialOperationAdmission? = null, completion: (Result<Unit>) -> Unit) =
        walletSession.presentWalletAction(kind, id, admission, completion)

    private fun revealAccount(
        id: String,
        result: MethodChannel.Result,
        export: ((Result<ByteArray?>) -> Unit) -> Unit,
    ) =
        walletSession.revealAccount(id, result, export)

    private fun coverAccountDisplay() =
        walletSession.coverAccountDisplay()

    private fun configureVaultBiometrics(
        result: MethodChannel.Result,
        signingPolicy: WalletSigningPolicy? = null,
    ) =
        walletSession.configureVaultBiometrics(result, signingPolicy)

    private fun writeSlotPresentation(
        name: String,
        avatar: Int,
        expectedSession: ByteArray,
        result: MethodChannel.Result,
        completed: (Throwable?) -> Unit,
    ) =
        walletSession.writeSlotPresentation(name, avatar, expectedSession, result, completed)

    private fun inspectVaultWithViewing(result: MethodChannel.Result) =
        walletSession.inspectVaultWithViewing(result)

    // This is a native worker resource, not selected-session authority.
    private var sessionLockTask: SessionSelection.Lease? = null
    // Scheduling only: retain one foreground request behind the current executor.
    private var lifecycleLockForegroundRetryPending = false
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
        val capture = scanSession.currentCapture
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
    internal val cameraAdmissions = CameraAdmissionRegistry()
    internal val rustAdmission = AndroidRustAdmission()
    internal var privateWorkFactory: (Int) -> PrivateWork = ::RustPrivateWork
    private val privateWorkEffects = PrivateWorkEffects { privateWorkFactory(it) }
    internal val nativeVault: AndroidVaultCoordinator by lazy { createNativeVault(
        rustAdmission,
        { nativeScope?.owner ?: throw VaultFailure(VaultFailureCode.BUSY) },
        { cameraAdmissions.invalidate()?.invoke() },
    ) }
    internal val scanSession: AndroidScanSession = AndroidScanSession(this, object : AndroidScanSession.Host {
        override val nativeScope: NativeScope? get() = this@MainActivity.nativeScope
        override val isForeground: Boolean get() = this@MainActivity.isForeground
        override val custodyBusy: Boolean get() = this@MainActivity.custodyBusy
        override val custodyFault: Boolean get() = this@MainActivity.custodyFault
        override val custodyUnavailable: Boolean get() = this@MainActivity.custodyUnavailable
        override val accountChannel: MethodChannel? get() = this@MainActivity.accountChannel
        override val accountHandler: android.os.Handler get() = this@MainActivity.accountHandler
        override val requestKeepAwake: AndroidRequestKeepAwakeController get() = this@MainActivity.requestKeepAwake
        override val qrPresentation: QrPresentationController get() = this@MainActivity.qrPresentation
        override val appPrivacyCover: AppPrivacyCover get() = this@MainActivity.appPrivacyCover
        override val cameraPermission: AndroidCameraPermissionGate get() = this@MainActivity.cameraPermission
        override fun screenIsInteractive() =
            this@MainActivity.screenIsInteractive()
        override fun reserveScope(kind: ScopeKind, id: String) =
            this@MainActivity.reserveScope(kind, id)
        override fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit) =
            this@MainActivity.finishScope(scope, verified, delivery)
        override fun finishScope(kind: ScopeKind, id: String, verified: Boolean, delivery: () -> Unit) =
            this@MainActivity.finishScope(kind, id, verified, delivery)
    })

    internal val addressScans: AndroidVaultAddressScan by lazy { scanSession.createAddressScans() }
    internal open fun signingRoundNative(): SigningRoundNative = DirectSigningRoundNative

    internal val sharedSpends: AndroidSharedSpendCoordinator by lazy { scanSession.createSharedSpends() }
    internal val unifiedScans: AndroidUnifiedScanCoordinator by lazy { scanSession.createUnifiedScans() }
    internal val frozenPreview: AndroidFrozenPreviewHandoff by lazy { scanSession.createFrozenPreview() }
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
    private var biometricConfiguration: BiometricConfigurationOwner<NativeScope>? = null
    private var vaultInspectEpoch=0L
    private var wordDisplay: WordDisplayOwner? = null
    private var phraseAuthorizationReady: (() -> Unit)? = null
    private var extraWordInput: ExtraWordInputOwner? = null

    // Lifecycle callbacks and channel completions must see the same owners after an engine change.
    internal val setupSession: AndroidSetupSession = AndroidSetupSession(this, object : AndroidSetupSession.Host {
        override val nativeScope get() = this@MainActivity.nativeScope
        override val isForeground get() = this@MainActivity.isForeground
        override val custodyBusy get() = this@MainActivity.custodyBusy
        override val custodyFault get() = this@MainActivity.custodyFault
        override val credentialFlutterEngine get() = this@MainActivity.credentialFlutterEngine
        override val nativeWindowFocused get() = this@MainActivity.nativeWindowFocused
        override val probeExecutor get() = this@MainActivity.probeExecutor
        override val idlePreferences get() = this@MainActivity.idlePreferences
        override val privateWorkEffects get() = this@MainActivity.privateWorkEffects
        override val appPrivacyCover get() = this@MainActivity.appPrivacyCover
        override var pendingSetupInterruption: RecoverySetupInterruption? by this@MainActivity::pendingSetupInterruption
        override var recoveryOwner: AndroidRecoveryOwner? by this@MainActivity::recoveryOwner
        override var wordDisplay: WordDisplayOwner? by this@MainActivity::wordDisplay
        override var phraseAuthorizationReady: (() -> Unit)? by this@MainActivity::phraseAuthorizationReady
        override var extraWordInput: ExtraWordInputOwner? by this@MainActivity::extraWordInput
        override var phraseStarting: Boolean by this@MainActivity::phraseStarting
        override var phraseFault: Boolean by this@MainActivity::phraseFault
        override var recoveryStarting: Boolean by this@MainActivity::recoveryStarting
        override var recoveryFault: Boolean by this@MainActivity::recoveryFault
        override var setupFlow: SetupFlowOwner? by this@MainActivity::setupFlow
        override var setupScope: NativeScope? by this@MainActivity::setupScope
        override var setupReceipt: Map<String, Any>? by this@MainActivity::setupReceipt
        override var setupReceiptSavingRevision: Long? by this@MainActivity::setupReceiptSavingRevision
        override var setupReceiptCanAwaitCompletion: Boolean by this@MainActivity::setupReceiptCanAwaitCompletion
        override var setupBeginPending: Boolean by this@MainActivity::setupBeginPending
        override fun screenIsInteractive() =
            this@MainActivity.screenIsInteractive()
        override fun reserveScope(kind: ScopeKind, id: String) =
            this@MainActivity.reserveScope(kind, id)
        override fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit) =
            this@MainActivity.finishScope(scope, verified, delivery)
        override fun bindScopeWork(scope: NativeScope, workKind: Int) =
            this@MainActivity.bindScopeWork(scope, workKind)
        override fun showWalletLockFailureGuidance() =
            this@MainActivity.showWalletLockFailureGuidance()
        override fun publishSessionRetirement(publicFramePainted: Boolean) =
            this@MainActivity.publishSessionRetirement(publicFramePainted)
    })

    private var phraseStarting = false
    private var phraseFault = false
    private var recoveryStarting = false
    private var recoveryFault = false
    private var accountRevealId: String? = null
    private var accountObservation: AccountRevealObservationOwner? = null
    private var accountDisplayId: String? = null
    private var accountChannel: MethodChannel? = null
    private val securityLogObserver by lazy { AndroidWalletSecurityLogObserver(this) }
    private val accountHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val biometricFlow = BiometricConfigurationFlow<NativeScope>(
        this, accountHandler, active = { biometricConfiguration }, currentScope = { nativeScope },
        scopeIsCurrent = { nativeScope === it && it.owner.isCurrent },
        settleBiometricConfiguration = ::settleBiometricConfiguration,
        latchBiometricCleanupFault = ::latchBiometricCleanupFault,
    )
    private val custodyFault get() = scanSession.currentCapture?.hasCleanupFault == true || AndroidVaultStorageGate.process.hasCleanupFault || recoveryFault || phraseFault || wordDisplay?.cleanupUncertain == true || nativeVault.hasCleanupFault || sharedSpends.hasCleanupFault || addressScans.hasCleanupFault || unifiedScans.hasCleanupFault
    private val custodyUnavailable get() = walletFlow != null || biometricConfiguration != null || sessionSelection.isDraining() || AndroidVaultStorageGate.process.hasForeignOwner(nativeScope?.owner) || AndroidVaultStorageGate.process.removalPending || AndroidVaultStorageGate.process.hasCleanupFault || nativeVault.isBusy || recoveryStarting || setupBeginPending || setupFlow != null || recoveryOwner != null || phraseStarting || wordDisplay?.isTerminal == false || extraWordInput?.hasWork == true || accountRevealId != null || accountDisplayId != null || recoveryFault || phraseFault || nativeVault.hasCleanupFault
    private val custodyBusy get() = frozenPreview.hasOwner || custodyUnavailable || sharedSpends.hasOwner || sharedSpends.hasCleanupFault ||
        addressScans.hasOwner || addressScans.hasCleanupFault || scanSession.addressPrivacyPending || unifiedScans.hasOwner || scanSession.unifiedPrivacyPending
    internal open fun recoveryCustodyFault(): Boolean = custodyFault
    internal open fun recoveryCustodyBusy(): Boolean = custodyBusy
    @Volatile private var isForeground = false
    private val cameraPermission = AndroidCameraPermissionGate(AndroidVaultStorageGate.process)

    internal fun startAddressScan(id: String, result: MethodChannel.Result) = scanSession.startAddressScan(id, result)
    internal fun startSharedSpend(id: String, result: MethodChannel.Result) = scanSession.startSharedSpend(id, result)

    private var retiredPasscodeChangeId: String? = null

    internal fun presentRetirement(id: String, admission: CredentialOperationAdmission? = null,
        completion: (Result<VaultRetirementOutcome>) -> Unit) {
        presentWalletAction(5, id, admission = admission){outcome->
            completion(outcome.fold({Result.success(VaultRetirementOutcome.REMOVED)},{error->
                if((error as? VaultFailure)?.code==VaultFailureCode.CANCELLED)Result.success(VaultRetirementOutcome.CANCELLED)else Result.failure(error)
            }))
        }
    }

    private var setupFlow: SetupFlowOwner? = null
    private var setupScope: NativeScope? = null
    private var setupReceipt: Map<String, Any>? = null
    private var setupReceiptSavingRevision: Long? = null
    private var setupReceiptCanAwaitCompletion = false
    private var setupBeginPending = false

    internal open fun setupBiometricAvailability() = AndroidVaultBiometrics.setupAvailability(this)
    internal open fun setupBiometricName() = AndroidVaultBiometrics.displayName(this)

    internal open fun admitSetupFlow(request: SetupFlowRequest, result: MethodChannel.Result) =
        setupSession.admitSetupFlow(request, result)

    internal fun handleSetupFlow(command: String, arguments: Any?, result: MethodChannel.Result) =
        setupSession.handleSetupFlow(command, arguments, result)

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
                    if (parent?.quizProtected == true) setupSession.interruptSetupFlow()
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
            if (wasHeld) accountHandler.post { scanSession.currentCapture?.republishTorch() }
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
            wordInterrupted = setupSession::interruptWords,
            secretInput = { method, arguments, reply -> setupSession.receiveInput(flutterEngine, method, arguments, reply) },
        ) { method, request, reply -> setupSession.receiveDisplay(flutterEngine, method, request, reply) }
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
                if (walletPresentation.handleAvatar(call, result)) return@setMethodCallHandler
                if (walletSettings.handle(call, result)) return@setMethodCallHandler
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
                if (scanSession.handle(call, result)) return@setMethodCallHandler
                if (setupSession.handle(call, result)) return@setMethodCallHandler
                if (walletPresentation.handleSelection(call, result)) return@setMethodCallHandler
                if (vaultObservations.handle(call, result)) return@setMethodCallHandler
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
                    "networkState" -> {
                        if (call.arguments != null) result.error("invalid_argument", "Network inspection takes no arguments.", null)
                        else try { result.success(runtimeNetworkState()) }
                        catch (_: Exception) { result.error("vault_native", "Network could not be checked.", null) }
                    }
                    "beginQrPresentation" -> {
                        val request = PresentationRequest.beginQr(call.arguments)
                        when {
                            request == null -> result.error("invalid_argument", "Invalid QR presentation request.", null)
                            !isForeground -> result.error("vault_inactive", "QR presentation is unavailable now.", null)
                            !qrPresentation.begin(request.first, request.second, accountDisplayId) { id ->
                                id == accountDisplayId || id == scanSession.sharedDisplayId
                            } -> result.error("vault_unavailable", "QR presentation has no current native owner.", null)
                            else -> result.success(mapOf("version" to 1, "id" to request.first, "status" to "active"))
                        }
                    }
                    "endQrPresentation" -> {
                        val id = PresentationRequest.endQr(call.arguments)
                        if (id == null) result.error("invalid_argument", "Invalid QR presentation closure.", null)
                        else result.success(mapOf("version" to 1, "id" to id, "status" to if (qrPresentation.end(id)) "ended" else "absent"))
                    }
                    "beginWalletAddition" -> {
                        setupSession.handleBeginWalletAddition(call.arguments, result)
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
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CAMERA_CHANNEL_NAME)
            .setMethodCallHandler(scanSession::handlePermission)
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
            setupSession.interruptSetupFlow()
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

    private fun coverReviewDisplay(userCancelled: Boolean = false) = scanSession.coverReviewDisplay(userCancelled)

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
        val capture = scanSession.currentCapture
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
            scanSession.currentCapture?.pauseTorch()
            protectTransientOsCover()
        } else if (setupFlow?.displaySuspended == true) protectTransientOsCover()
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) scanSession.currentCapture?.republishTorch()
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
        setupSession.interruptSetupFlow()
        recoveryOwner?.interrupt()
        if (!isChangingConfigurations) pendingSetupInterruption = null
        wordDisplay?.interrupt()
        extraWordInput?.close()
        scanSession.interruptScanOwners()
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
        scanSession.completePermission(requestCode, permissions, grantResults)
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

    private val walletSettings = WalletSettingsChannel(
        readable = { isForeground && !custodyUnavailable },
        enabled = { AndroidVaultBiometrics.configuredForSettings(this, it) },
        signing = { AndroidVaultBiometrics.signingSettings(this, it) },
        biometricName = { AndroidVaultBiometrics.displayName(this) },
        biometricAvailable = { AndroidVaultBiometrics.isAvailable(this) },
        configure = ::configureVaultBiometrics,
    )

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

    private fun cancelBiometricConfigurationForLifecycle() = biometricFlow.cancelForLifecycle()

    private fun settleBiometricConfiguration(owner: BiometricConfigurationOwner<NativeScope>, status: String) {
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
                    if (!biometricFlow.selectionIsCurrent(owner, authorizationDeadline))
                        throw VaultFailure(VaultFailureCode.CANCELLED)
                    val ticket = owner.publicationTicket ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                    owner.publicationLifetime.commit(ticket) {
                        if (owner.wasConfigured) disableVaultBiometrics(owner.binding.walletId)
                        if (vaultBiometricsConfigured(owner.binding.walletId) != !owner.wasConfigured)
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        if (!biometricFlow.selectionIsCurrent(owner, authorizationDeadline))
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

    private fun finishBiometricConfigurationScope(owner: BiometricConfigurationOwner<NativeScope>, delivery: () -> Unit) {
        val scope = owner.scope.also { owner.scope = null }
        val finish = delivery
        if (scope == null) finish()
        else finishScope(scope, !AndroidVaultStorageGate.process.hasCleanupFault, finish)
    }

    private fun disableBiometricConfiguration(owner: BiometricConfigurationOwner<NativeScope>) {
        try {
            disableVaultBiometrics(owner.binding.walletId)
        } catch (_: Exception) {
            latchBiometricCleanupFault()
        }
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

    private val walletPresentation = WalletPresentationChannel(
        foreground = { isForeground },
        available = { isForeground && !custodyFault && !custodyBusy },
        context = { nativeVault.passphraseContextKind() },
        network = { if (VaultNetwork.selected() == VaultNetwork.MAINNET) 0 else 1 },
        write = ::writeSlotPresentation,
    )

    internal fun createCaptureRecord(admission: CameraAdmission, resources: ScanCaptureResources) =
        scanSession.createCaptureRecord(admission, resources)
    internal fun acquireCaptureUse(record: ScanCaptureRecord) = scanSession.acquireCaptureUse(record)
    internal fun cameraPreviewPresentation(record: ScanCaptureRecord, physical: CameraAdmission, viewId: Int) =
        scanSession.cameraPreviewPresentation(record, physical, viewId)
    internal fun cancelCaptureConsumer(record: ScanCaptureRecord, admission: CameraAdmission, reason: VaultFailureCode) =
        scanSession.cancelCaptureConsumer(record, admission, reason)
    internal fun captureCleanupFailed(record: ScanCaptureRecord) = scanSession.captureCleanupFailed(record)
    internal fun canDeliverCameraPreflight() = scanSession.canDeliverCameraPreflight()
    internal fun cameraAllowed(handle: String) = scanSession.cameraAllowed(handle)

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

    private val vaultObservations = VaultObservationChannel(
        admission = rustAdmission,
        storage = AndroidVaultStorageGate.process,
        worker = probeExecutor,
        ui = java.util.concurrent.Executor { runOnUiThread(it) },
        foreground = { isForeground },
        fault = { custodyFault },
        busy = { custodyBusy },
        inventory = ::inspectNativeInventory,
        capacity = ::inspectNativeCapacityReached,
        capabilities = ::inspectCapabilities,
        observePrivacy = { appPrivacyCover.observeInventory(it) },
        inventoryReply = ::inventoryWithSetupInterruption,
        acknowledge = ::acknowledgeSetupInterruption,
    )

    private fun vaultChannelCode(code: VaultFailureCode): String = androidVaultChannelCode(code)

    private fun randomPrivateId(): String = ByteArray(32).also(SecureRandom()::nextBytes)
        .joinToString("") { "%02x".format(it) }

    private companion object {
        const val CLEARED_FAILURE_RETRIES = 20
        val oneTimeVerificationProcessState = ExperimentalSettings.State()
        const val CHANNEL_NAME = "com.keplr.vizor.vault/native"
        const val CAMERA_CHANNEL_NAME = "com.keplr.vizor.vault/camera"
        const val CAMERA_VIEW_TYPE = "com.keplr.vizor.vault/qr-camera"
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
