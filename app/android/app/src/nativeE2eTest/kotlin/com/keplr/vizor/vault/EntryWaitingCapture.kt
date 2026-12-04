package com.keplr.vizor.vault

import android.app.Instrumentation
import android.graphics.Bitmap
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.TextView
import java.io.File
import org.json.JSONArray
import org.json.JSONObject

/** Scoped stills of the real public-fixture flow. Observes state; never holds native work or delivery. */
internal class EntryWaitingCapture(
    private val actor: Instrumentation,
    private val activity: E2EMainActivity,
    private val theme: AppAppearance.Theme,
    private val pin: Boolean,
) {
    val directory = File(activity.filesDir,
        "entry-waiting-${theme.wire}-${if (pin) "pin" else "password"}-${SystemClock.uptimeMillis()}").apply { mkdirs() }
    private val records = JSONArray()
    private val window = activity.window
    private val secure = WindowManager.LayoutParams.FLAG_SECURE
    private var removed = false

    init {
        check(activity.packageName == "com.keplr.vizor.vault.e2e")
        check(activity.intent.getBooleanExtra("vaultPasswordCustodyCapture", false) && activity.multiWalletStoreMode)
        check(activity.intent.getStringExtra("vaultE2ERootNamespace")?.matches(
            Regex("entry-waiting-[a-f0-9-]{36}")) == true)
        check(theme != AppAppearance.Theme.SYSTEM)
    }

    private data class Snapshot(
        val view: View, val owner: Any?, val lease: Any?, val request: Long,
        val mutation: Long, val storage: Long, val rust: Long,
    )

    fun event(phase: String) {
        records.put(JSONObject().put("phase", phase).put("uptimeMs", SystemClock.uptimeMillis()))
    }

    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun views() = descendants(window.decorView)
    private fun mainField(name: String) = field(activity, name)
    private fun mainFlag(name: String): Boolean = MainActivity::class.java.getDeclaredMethod(name)
        .apply { isAccessible = true }.invoke(activity) as Boolean
    private fun admission() = mainField("rustAdmission") as AndroidRustAdmission
    private fun root() = activity.findViewById<ViewGroup>(android.R.id.content)
    private fun common(): Boolean = !activity.isDestroyed && activity.window === window &&
        activity.hasWindowFocus() && mainField("isForeground") == true &&
        AppAppearance.isDark(activity) == (theme == AppAppearance.Theme.DARK)
    private fun snapshot(view: View, owner: Any? = null, lease: Any? = null) = Snapshot(view, owner, lease,
        mainField("vaultInspectEpoch") as Long, mainField("walletEntryMutationGeneration") as Long,
        AndroidVaultStorageGate.process.presentationGeneration(), admission().ticket())

    private fun noPrivateOwner(): Boolean {
        val gate = AndroidVaultStorageGate.process
        return common() && mainField("nativeScope") == null && mainField("walletFlow") == null &&
            !activity.nativeVault.isBusy && !activity.nativeVault.hasCleanupFault &&
            !gate.hasForeignOwner(null) && !gate.removalPending && !gate.hasCleanupFault &&
            !mainFlag("getCustodyBusy") && !mainFlag("getCustodyFault") &&
            views().none { it is WalletCredentialOverlay || it is AndroidRecoveryOverlay ||
                it is AndroidPhraseOverlay || it is AndroidPassphraseOverlay || it is NativeSecretWordCell }
    }

    private fun publicSnapshot(): Snapshot? {
        if (!noPrivateOwner() || mainField("walletEntryWaiting") != null ||
            views().any { it is WalletEntryWaitingPlate }) return null
        val ticket = AndroidVaultStorageGate.process.observationTicket() ?: return null
        if (!AndroidVaultStorageGate.process.isObservationCurrent(ticket)) return null
        return snapshot(root())
    }

    private fun waitingSnapshot(): Snapshot? {
        if (!noPrivateOwner()) return null
        val lease = mainField("walletEntryWaiting") ?: return null
        val plate = field(lease, "plate") as? WalletEntryWaitingPlate ?: return null
        if (field(lease, "window") !== window || field(lease, "published") != true ||
            field(lease, "requestEpoch") != mainField("vaultInspectEpoch") ||
            field(lease, "mutationGeneration") != mainField("walletEntryMutationGeneration") ||
            field(lease, "storageGeneration") != AndroidVaultStorageGate.process.presentationGeneration()) return null
        val completed = field(lease, "completedRustTicket") as? Long ?: return null
        val storage = field(lease, "homeStorageTicket") as? Long ?: return null
        if (!admission().isCurrent(completed) || !AndroidVaultStorageGate.process.isObservationCurrent(storage) ||
            field(field(lease, "gate")!!, "opened") != true) return null
        if (plate.parent !== root() || !plate.isAttachedToWindow || !plate.isShown ||
            plate.alpha != 1f || !plate.isOpaque || plate.childCount != 2 ||
            plate.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != false) return null
        val children = descendants(plate).drop(1)
        if (children.count { it is TextView && it.isAccessibilityHeading } != 1 ||
            children.count { it is ImageView } != 1 || children.any { it.isEnabled || it.hasOnClickListeners() } ||
            children.any { it is EditText || it is Button || it is NativeSecretWordCell }) return null
        val returns = field(NativeEntryMotion, "returns") as Map<*, *>
        if (returns[root()] != null || mainField("walletEntryPrivacyCover") != null) return null
        return snapshot(plate, lease = lease)
    }

    private fun credentialSnapshot(purpose: WalletPasscodePurpose): Snapshot? {
        if (!common()) return null
        val overlay = views().singleOrNull { it.isShown && if (pin) it is WalletPasscodeOverlay else it is WalletPasswordOverlay }
            ?: return null
        if (field(overlay, "purpose") != purpose || (overlay as WalletCredentialOverlay).blocksUserBack ||
            (overlay as ViewGroup).getChildAt(0)?.alpha != 1f || views().any { it is NativeSecretWordCell }) return null
        if (pin && (field(overlay, "input") as WalletPasscode).count != 0) return null
        if (descendants(overlay).filterIsInstance<EditText>().any { it.text.isNotEmpty() }) return null
        val owner = mainField("nativeScope") ?: return null
        if (mainField("walletFlow") == null || mainField("walletFlowKind") != if (purpose == WalletPasscodePurpose.DELETE) 5 else 1)
            return null
        return snapshot(overlay, owner = owner)
    }

    /** Predicate is rechecked before unsecuring, after compositor update and after the still. */
    private fun still(phase: String, visible: () -> Boolean = { true }, predicate: () -> Snapshot?): Boolean {
        if (!visible()) return false
        val before = main { predicate() } ?: return false
        val started = SystemClock.uptimeMillis()
        var image: Bitmap? = null
        var matched = false
        val armed = main {
            check(window.attributes.flags and secure != 0)
            if (!common() || predicate() != before) false
            else { window.clearFlags(secure); true }
        }
        if (!armed) return false
        try {
            // Give FLAG_SECURE's compositor update one ordinary frame; no work or ACK is held.
            SystemClock.sleep(34)
            if (visible() && main { predicate() == before }) {
                image = actor.uiAutomation.takeScreenshot()
                matched = visible() && main { predicate() == before }
            }
        } finally {
            main { window.addFlags(secure); check(window.attributes.flags and secure != 0) }
        }
        val bitmap = image
        if (!matched || bitmap == null || !visible() || !main { predicate() == before }) {
            bitmap?.recycle()
            records.put(JSONObject().put("phase", phase).put("uptimeMs", started)
                .put("captured", false).put("reason", "Public predicate changed before the scoped still completed"))
            return false
        }
        val name = "$phase.png"
        try { File(directory, name).outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) } }
        finally { bitmap.recycle() }
        records.put(JSONObject().put("phase", phase).put("uptimeMs", started)
            .put("captureCompletedUptimeMs", SystemClock.uptimeMillis()).put("captured", true).put("image", name)
            .put("sameActivityWindowAndGeneration", true).put("secureFlagRestored", true)
            .put("noPrivateNativeOwner", before.owner == null).put("actualWaitingLease", before.lease != null))
        return true
    }

    fun requiredCredentialStill(phase: String, purpose: WalletPasscodePurpose) {
        await { main { credentialSnapshot(purpose) != null } }
        check(still(phase) { credentialSnapshot(purpose) }) { "Credential still predicate changed" }
    }

    fun requiredPublicStill(phase: String, visible: () -> Boolean) {
        await { visible() && main { publicSnapshot() != null } }
        check(still(phase, visible) { publicSnapshot() }) { "Public still predicate changed" }
    }

    fun observeTransition(phase: String, terminalVisible: () -> Boolean, waiting: Boolean,
        beforeTerminalCheck: (() -> Unit)? = null,
        pendingVisible: () -> Boolean = { false }) {
        val started = SystemClock.uptimeMillis()
        var attempted = false
        var captured = false
        await {
            if (!attempted && (if (waiting) main { waitingSnapshot() != null } else
                    pendingVisible() && main { publicSnapshot() != null && activity.inspectNativeInventory().state == VaultInventoryState.EMPTY })) {
                attempted = true
                captured = still(phase, if (waiting) ({ true }) else pendingVisible) {
                    if (waiting) waitingSnapshot()
                    else if (activity.inspectNativeInventory().state == VaultInventoryState.EMPTY) publicSnapshot() else null
                }
            }
            // Actor UI actions stay outside the main-thread native snapshot predicates.
            beforeTerminalCheck?.invoke()
            terminalVisible()
        }
        if (!captured) records.put(JSONObject().put("phase", phase).put("uptimeMs", started)
            .put("captured", false).put("reason", "Optional public transient was too brief or its exact predicate did not survive capture"))
        event("$phase-terminal-visible")
    }

    fun requiredRemovedStill(visible: () -> Boolean) {
        await { visible() && main { publicSnapshot() != null && activity.inspectNativeInventory().state == VaultInventoryState.EMPTY } }
        requiredPublicStill("removed") { visible() && main { activity.inspectNativeInventory().state == VaultInventoryState.EMPTY } }
        removed = true
    }

    fun finish() {
        check(main { window.attributes.flags and secure != 0 })
        File(directory, "receipt.json").writeText(JSONObject()
            .put("schema", "vault.android-entry-public-capture.v1").put("publicFixtureOnly", true)
            .put("theme", theme.wire).put("credential", if (pin) "pin" else "password")
            .put("realRemovalSurfaceReached", removed).put("deliveryHoldInstalled", false)
            .put("workerStoreOrCancellationChanged", false).put("osHardwareAuthenticationEstablished", false)
            .put("frames", records).toString(2))
    }

    private fun await(predicate: () -> Boolean) {
        val deadline = SystemClock.uptimeMillis() + 25_000
        while (!predicate() && SystemClock.uptimeMillis() < deadline) SystemClock.sleep(10)
        check(predicate()) { "Public fixture transition did not reach its real product surface" }
    }
    private fun <T> main(body: () -> T): T {
        if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) return body()
        var result: Result<T>? = null
        actor.runOnMainSync { result = runCatching(body) }
        return checkNotNull(result).getOrThrow()
    }
    companion object {
        fun field(value: Any, name: String): Any? {
            var type: Class<*>? = value.javaClass
            while (type != null) {
                val current = type
                runCatching { current.getDeclaredField(name) }.getOrNull()?.let {
                    return it.apply { isAccessible = true }.get(value)
                }
                type = current.superclass
            }
            error("Missing excluded actor observation field: $name")
        }
    }
}
