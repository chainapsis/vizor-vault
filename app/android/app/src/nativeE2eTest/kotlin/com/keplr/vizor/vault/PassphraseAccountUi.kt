package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import io.flutter.embedding.android.FlutterView

/** Public fixtures only. Drives the actual Flutter input client, never native
 * session/capability state. No screenshots, clipboard or retained AX tree. */
internal class PassphraseAccountUi(private val actor: Instrumentation, private val activity: Activity) {
    companion object {
        const val SCREEN = "vault.screen.passphrase_account"
        const val PRIMARY = "vault.passphraseAccount.primary"
        const val CONFIRMATION = "vault.passphraseAccount.confirmation"
        const val SUBMIT = "vault.passphraseAccount.submit"
    }
    init {
        val info = actor.uiAutomation.serviceInfo
        info.flags = info.flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
        actor.uiAutomation.serviceInfo = info
    }
    fun isVisible() = node(SCREEN, false) != null
    fun awaitReady() = await { node(PRIMARY)?.isEnabled == true && node(CONFIRMATION)?.isEnabled == true }
    fun submitEnabled() = node(SUBMIT)?.isEnabled == true
    fun submit() = click(SUBMIT)
    fun back() = click("vault.action.back")
    fun keyboardGeometry(): org.json.JSONObject {
        click(PRIMARY)
        await { activity.window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) == true }
        val evidence = org.json.JSONObject().put("imeVisible", true)
            .put("defaultInputMethod", android.provider.Settings.Secure.getString(
                activity.contentResolver, android.provider.Settings.Secure.DEFAULT_INPUT_METHOD))
        for (id in listOf(PRIMARY, CONFIRMATION, SUBMIT, "vault.action.back")) {
            if (id == PRIMARY || id == CONFIRMATION) click(id)
            val field = checkNotNull(node(id))
            val bounds = android.graphics.Rect().also(field::getBoundsInScreen)
            val visible = android.graphics.Rect()
            actor.runOnMainSync { activity.window.decorView.getWindowVisibleDisplayFrame(visible) }
            check(field.isVisibleToUser && visible.contains(bounds)) { "Public passphrase-account control is outside keyboard viewport" }
            evidence.put(id, org.json.JSONObject().put("bounds", bounds.toShortString())
                .put("viewport", visible.toShortString()).put("reachable", true))
        }
        return evidence
    }
    fun fill(primary: String, confirmation: String) {
        awaitReady()
        type(PRIMARY, primary)
        type(CONFIRMATION, confirmation)
        // InputConnection delivery and the Flutter semantics frame are
        // asynchronous to Android's main-loop idle notification.
        await { submitEnabled() }
    }

    /** Unicode uses the same public InputConnection boundary as an IME. This
     * does not establish any particular provider's keyboard/privacy behavior. */
    fun type(id: String, value: String) {
        require(id == PRIMARY || id == CONFIRMATION)
        val bytes = value.toByteArray(Charsets.UTF_8)
        try { require(value.length <= 1024 && bytes.size <= 256) }
        finally { bytes.fill(0) }
        click(id)
        await {
            var committed = false
            actor.runOnMainSync {
                val flutter = descendants(activity.window.decorView).filterIsInstance<FlutterView>().single()
                val info = EditorInfo()
                val connection = flutter.onCreateInputConnection(info) ?: return@runOnMainSync
                check(info.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
                connection.beginBatchEdit()
                try {
                    connection.finishComposingText()
                    check(connection.deleteSurroundingText(1024, 1024))
                    check(connection.commitText(value, 1))
                    committed = true
                } finally { connection.endBatchEdit() }
            }
            committed
        }
        actor.waitForIdleSync()
    }

    fun assertValueFreePurposeNodes(): Int {
        for ((id, label) in listOf(PRIMARY to "Passphrase", CONFIRMATION to "Confirm passphrase")) {
            val field = checkNotNull(node(id, false))
            check(field.contentDescription?.toString() == label || field.text?.toString() == label)
            check(field.text == null || field.text?.toString() == label)
            check(field.hintText == null && !field.isEditable)
            check(field.extras.isEmpty && field.availableExtraData.isEmpty())
            check(field.actionList.none { it.id in setOf(AccessibilityNodeInfo.ACTION_SET_TEXT,
                AccessibilityNodeInfo.ACTION_COPY, AccessibilityNodeInfo.ACTION_CUT, AccessibilityNodeInfo.ACTION_PASTE) })
        }
        return 2
    }

    private fun click(id: String) {
        check(Looper.myLooper() != Looper.getMainLooper())
        await {
            var target = node(id, false)
            while (target != null) {
                if (target.isVisibleToUser && target.isEnabled && target.isClickable &&
                    target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return@await true
                target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
                target = target.parent
            }
            find { it.isScrollable && it.actionList.any { action -> action.id == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD } }
                ?.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            false
        }
        actor.waitForIdleSync()
    }
    private fun node(id: String, visible: Boolean = true) =
        find { it.viewIdResourceName == id && (!visible || it.isVisibleToUser) }
    private fun find(matches: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        fun visit(value: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (matches(value)) return value
            repeat(value.childCount) { value.getChild(it)?.let { child -> visit(child)?.let { return it } } }
            return null
        }
        val roots = listOfNotNull(actor.uiAutomation.rootInActiveWindow) + actor.uiAutomation.windows.mapNotNull { it.root }
        return roots.firstNotNullOfOrNull { root ->
            if (root.packageName?.toString() == actor.targetContext.packageName) visit(root) else null
        }
    }
    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun await(predicate: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 15_000
        while (SystemClock.elapsedRealtime() < deadline) {
            if (predicate()) return
            SystemClock.sleep(25)
        }
        error("Flutter passphrase-account public control did not settle")
    }
}
