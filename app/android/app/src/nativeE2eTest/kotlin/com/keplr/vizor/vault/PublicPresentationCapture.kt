package com.keplr.vizor.vault

import android.app.Instrumentation
import android.graphics.Bitmap
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import java.io.File
import org.json.JSONArray
import org.json.JSONObject

/** Actual Flutter compositor stills of known-public metadata, before account disclosure. */
internal class PublicPresentationCapture(
    private val actor: Instrumentation,
    private val activity: E2EMainActivity,
    private val profile: String,
) {
    val directory = File(activity.filesDir, "polish-catalog").apply { mkdirs() }
    val metricsFile = File(directory, "metrics-$profile.json")
    private val metrics = JSONArray()
    private val window = activity.window
    private val secure = WindowManager.LayoutParams.FLAG_SECURE
    private val authCount = activity.testAuth.snapshot().length()
    private data class Current(val selected: String, val request: Long, val privacy: AppPrivacyTuple, val storage: Long, val rust: Long)

    init {
        check(activity.packageName == "com.keplr.vizor.vault.e2e" && activity.multiWalletStoreMode)
        check(activity.intent.getStringExtra("vaultE2ERootNamespace")?.matches(Regex("public-presentation-[a-f0-9-]{36}")) == true)
        check(profile in setOf("light", "dark"))
    }
    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun field(name: String) = EntryWaitingCapture.field(activity, name)
    private fun flag(name: String): Boolean = MainActivity::class.java.getDeclaredMethod(name)
        .apply { isAccessible = true }.invoke(activity) as Boolean

    private fun current(): Current? {
        val gate = AndroidVaultStorageGate.process
        if (activity.isDestroyed || activity.window !== window || !activity.hasWindowFocus() ||
            field("isForeground") != true || field("nativeScope") != null || field("walletFlow") != null ||
            field("accountRevealId") != null || field("accountDisplayId") != null ||
            activity.pairingContextExport != null || activity.nativeVault.isBusy || activity.nativeVault.hasCleanupFault ||
            gate.hasForeignOwner(null) || gate.removalPending || gate.hasCleanupFault ||
            flag("getCustodyBusy") || flag("getCustodyFault") || activity.testAuth.snapshot().length() != authCount ||
            activity.nativeVault.passphraseContextKind() != AndroidPassphraseContextKind.BASE ||
            AppAppearance.isDark(activity) != profile.endsWith("dark") ||
            window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != false) return null
        if (WordDisplayUi(actor).isVisible() || (field("wordDisplay") as? WordDisplayOwner)?.borrowed == true ||
            CredentialUi(actor).isVisible() || RecoveryInputUi(actor, activity).isVisible() || field("recoveryOwner") != null ||
            descendants(window.decorView).any { it is AndroidPassphraseOverlay }) return null
        val privacy = (field("appPrivacyCover\$delegate") as Lazy<*>).value as AppPrivacyCover
        if (privacy.held || (field("credentialOperations") as? CredentialOperationRegistry)?.hasPrivateWork == true) return null
        val tuple = EntryWaitingCapture.field(EntryWaitingCapture.field(privacy, "gate")!!, "current") as AppPrivacyTuple
        val ticket = gate.observationTicket() ?: return null
        if (!gate.isObservationCurrent(ticket)) return null
        // Existing opaque selection-session identity only; never copied into images, metrics or logs.
        val selected = WalletPresentation.read().session
        return Current(selected, field("vaultInspectEpoch") as Long, tuple,
            gate.presentationGeneration(), (field("rustAdmission") as AndroidRustAdmission).ticket())
    }

    fun record(id: String, visible: () -> Boolean) {
        check(id in setOf("wallet-name", "connect-introduction"))
        val started = SystemClock.uptimeMillis()
        val output = File(directory, "polish-android-$id-$profile-s1.png")
        if (output.exists()) check(output.delete()) { "Previous test-owned capture could not be replaced" }
        val before = if (visible()) main { current() } else null
        var image: Bitmap? = null
        var matched = false
        if (before != null) {
            val armed = main {
                check(window.attributes.flags and secure != 0)
                if (current() != before) false else { window.clearFlags(secure); true }
            }
            if (armed) try {
                actor.waitForIdleSync()
                SystemClock.sleep(120)
                if (visible() && main { current() == before }) {
                    image = actor.uiAutomation.takeScreenshot()
                    matched = visible() && main { current() == before }
                }
            } finally { main { window.addFlags(secure); check(window.attributes.flags and secure != 0) } }
        }
        val bitmap = image
        val accepted = matched && bitmap != null && visible() && main { current() == before }
        val item = JSONObject().put("screen_id", id).put("profile", profile).put("uptime_ms", started)
            .put("public_fixture_only", true).put("actual_flutter_screen", true).put("captured", accepted)
            .put("capture_method", "isolated E2E UiAutomation compositor still; secure flag restored")
            .put("flag_secure_restored", main { window.attributes.flags and secure != 0 })
        try {
            if (accepted) {
                val name = output.name
                output.outputStream().use { check(checkNotNull(bitmap).compress(Bitmap.CompressFormat.PNG, 100, it)) }
                item.put("image", name).put("pixel_width", bitmap!!.width).put("pixel_height", bitmap.height)
                    .put("same_selected_window_and_generations", true).put("no_authentication_or_account_disclosure", true)
            } else item.put("missing", "Exact public screen/action, selection, idle owner or IME predicate was unavailable or changed")
        } finally { bitmap?.recycle(); metrics.put(item) }
    }
    fun finish() {
        check(main { window.attributes.flags and secure != 0 })
        metricsFile.writeText(metrics.toString(2))
    }
    private fun <T> main(body: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return body()
        var result: Result<T>? = null
        actor.runOnMainSync { result = runCatching(body) }
        return checkNotNull(result).getOrThrow()
    }
}
