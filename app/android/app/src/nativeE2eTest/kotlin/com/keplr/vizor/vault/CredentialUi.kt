package com.keplr.vizor.vault

import android.app.Instrumentation
import android.accessibilityservice.AccessibilityServiceInfo
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo

/** Drives the real Flutter form. No native input, channel replies or authority
 * are injected. Values passed here must be public synthetic fixtures. */
internal class CredentialUi(private val actor: Instrumentation) {
    init {
        val info = actor.uiAutomation.serviceInfo
        val required = AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or
            AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
        if (info.flags and required != required) {
            info.flags = info.flags or required
            actor.uiAutomation.serviceInfo = info
        }
    }
    fun isVisible(): Boolean = node("vault.screen.credential") != null
    fun isWaitingVisible(): Boolean = node("vault.screen.wallet_entry_waiting") != null
    fun isPin(): Boolean = node("vault.credential.pin.key.1") != null
    fun isPassword(): Boolean = node("vault.credential.password.primary") != null
    fun hasLabel(label: String): Boolean = find { it.contentDescription?.toString() == label || it.text?.toString() == label } != null

    fun awaitPrompt(label: String) = await { isVisible() && hasLabel(label) }

    fun enterPin(digits: IntArray = intArrayOf(1, 2, 3, 4, 5, 6)) {
        require(digits.size == 6 && digits.all { it in 0..9 })
        enterPinPrefix(digits)
    }

    fun enterPinPrefix(digits: IntArray) {
        require(digits.size in 1..6 && digits.all { it in 0..9 })
        await { isPin() }
        digits.forEach { clickId("vault.credential.pin.key.$it") }
    }

    /** Returns elapsed milliseconds from the last PIN digit tap until [settled]. */
    fun enterPinMeasured(digits: IntArray, timeoutMs: Long = 30_000, settled: () -> Boolean): Long {
        require(digits.size in 1..6 && digits.all { it in 0..9 })
        await { isPin() }
        digits.dropLast(1).forEach { clickId("vault.credential.pin.key.$it") }
        val id = "vault.credential.pin.key.${digits.last()}"
        var target: AccessibilityNodeInfo? = null
        await { target = clickableTarget(id); target != null }
        val started = SystemClock.elapsedRealtime()
        check(checkNotNull(target).performAction(AccessibilityNodeInfo.ACTION_CLICK))
        val deadline = started + timeoutMs
        while (!settled() && SystemClock.elapsedRealtime() < deadline) SystemClock.sleep(10)
        check(settled()) { "measured credential action did not settle" }
        return SystemClock.elapsedRealtime() - started
    }

    private fun clickableTarget(id: String): AccessibilityNodeInfo? {
        var target = node(id, includeHidden = true)
        while (target != null) {
            if (target.isVisibleToUser && target.isEnabled && target.isClickable) return target
            if (!target.isVisibleToUser)
                target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
            target = target.parent
        }
        return null
    }

    fun enterPassword(value: String, confirmation: String? = null) {
        require(value.length in 8..64 && value.all { it.code in 0x21..0x7e })
        typePassword("vault.credential.password.primary", value)
        val repeated = confirmation ?: value.takeIf {
            hasLabel("Set a password") || node("vault.credential.password.confirmation", includeHidden = true) != null
        }
        if (repeated != null) {
            require(repeated.length in 8..64 && repeated.all { it.code in 0x21..0x7e })
            typePassword("vault.credential.password.confirmation", repeated)
        }
        clickId("vault.credential.submit")
    }

    fun fillPassword(value: String) {
        require(value.length <= 64 && value.all { it.code in 0x21..0x7e })
        typePassword("vault.credential.password.primary", value)
    }

    fun submitEnabled(): Boolean = node("vault.credential.submit")?.isEnabled == true

    private fun typePassword(id: String, value: String) {
        check(Looper.myLooper() != Looper.getMainLooper())
        clickId(id)
        actor.sendKeyDownUpSync(KeyEvent.KEYCODE_MOVE_END)
        repeat(64) { actor.sendKeyDownUpSync(KeyEvent.KEYCODE_DEL) }
        actor.sendStringSync(value)
        actor.waitForIdleSync()
    }

    fun switchMethod(password: Boolean) {
        if (password && isPassword() || !password && isPin()) return
        clickLabel(if (password) "Use a password" else "Use a 6-digit PIN")
        await { if (password) isPassword() else isPin() }
    }

    fun back() = clickId("vault.action.back")
    fun cancel() = clickId("vault.action.cancel")

    private fun clickId(id: String) = click(
        candidate = { node(id, includeHidden = true) },
        reveal = {
            val direction = if (id == "vault.credential.password.primary")
                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD else AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
            find { it.className?.toString() == "android.widget.ScrollView" && it.isScrollable &&
                it.actionList.any { action -> action.id == direction } }?.performAction(direction)
        },
    )
    private fun clickLabel(label: String) = click { find { it.contentDescription?.toString() == label } }
    private fun click(reveal: (() -> Unit)? = null, candidate: () -> AccessibilityNodeInfo?) {
        check(Looper.myLooper() != Looper.getMainLooper())
        await {
            var target = candidate()
            while (target != null) {
                if (target.isVisibleToUser && target.isEnabled && target.isClickable &&
                    target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return@await true
                if (!target.isVisibleToUser) target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
                target = target.parent
            }
            reveal?.invoke()
            false
        }
        actor.waitForIdleSync()
    }

    fun node(id: String, includeHidden: Boolean = false) =
        find(visibleOnly = !includeHidden) { it.viewIdResourceName == id }
    private fun find(visibleOnly: Boolean = true, matches: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        fun visit(value: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if ((!visibleOnly || value.isVisibleToUser) && matches(value)) return value
            repeat(value.childCount) { index -> value.getChild(index)?.let { visit(it)?.let { found -> return found } } }
            return null
        }
        val roots = listOfNotNull(actor.uiAutomation.rootInActiveWindow) +
            actor.uiAutomation.windows.mapNotNull { it.root }
        return roots.firstNotNullOfOrNull { root ->
            if (root.packageName?.toString() == actor.targetContext.packageName) visit(root) else null
        }
    }

    private fun await(predicate: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 15_000
        while (SystemClock.elapsedRealtime() < deadline) {
            if (predicate()) return
            SystemClock.sleep(25)
        }
        error("Flutter credential control did not settle")
    }
}
