package com.keplr.vizor.vault

import android.app.Instrumentation
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo

/** Drives the actual public Flutter Lock page. It cannot ACK or select native state directly. */
internal class SetupLockUi(private val actor: Instrumentation) {
    fun isVisible(): Boolean = node("vault.screen.setup_lock") != null

    fun select(password: Boolean = false, biometrics: Boolean = false) {
        await { isVisible() }
        click(if (password) "vault.setup.lock.method.password" else "vault.setup.lock.method.pin")
        if (biometrics) {
            click("vault.setup.lock.biometrics.switch")
            await { node("vault.setup.lock.biometrics.switch")?.isChecked == true }
        }
        // The actual Flutter Lock page owns selection and Continue readiness.
        click("vault.setup.lock.continue")
        await { !isVisible() }
    }

    private fun click(id: String) {
        await {
            var candidate = node(id)
            while (candidate != null) {
                if (candidate.isVisibleToUser && candidate.isEnabled && candidate.isClickable &&
                    candidate.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return@await true
                candidate = candidate.parent
            }
            false
        }
        actor.waitForIdleSync()
    }

    private fun node(id: String): AccessibilityNodeInfo? {
        val root = actor.uiAutomation.rootInActiveWindow ?: return null
        if (root.packageName?.toString() != actor.targetContext.packageName) return null
        fun visit(current: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (current.isVisibleToUser && current.viewIdResourceName == id) return current
            repeat(current.childCount) { index -> current.getChild(index)?.let { child ->
                visit(child)?.let { return it }
            } }
            return null
        }
        return visit(root)
    }

    private fun await(predicate: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 15_000L
        while (SystemClock.elapsedRealtime() < deadline) {
            if (predicate()) return
            SystemClock.sleep(25)
        }
        error("Flutter setup Lock action did not settle")
    }
}
