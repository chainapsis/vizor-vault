package com.keplr.vizor.vault

import android.app.Instrumentation
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo

/** Real Flutter public controls; no native phase, proof, action or ACK is injected. */
internal class SetupBackupUi(private val actor: Instrumentation) {
    fun introductionVisible() = node("vault.screen.setup_backup_introduction") != null
    fun exhaustedVisible() = node("vault.screen.setup_backup_exhausted") != null
    fun confirmedVisible() = node("vault.screen.setup_backup_confirmed") != null
    fun savingVisible() = node("vault.setup.commit.busy") != null
    fun saveEnabled() = node("vault.setup.backup.save")?.isEnabled == true
    fun revealWords() { await { introductionVisible() }; click("vault.setup.backup.reveal_words") }
    fun showWordsAgain() { await { exhaustedVisible() }; click("vault.setup.backup.show_words_again") }
    fun save() { await { confirmedVisible() }; click("vault.setup.backup.save") }
    fun exit() {
        check(!savingVisible())
        if (exhaustedVisible()) {
            check(actor.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        } else {
            check(introductionVisible() || confirmedVisible())
            click("vault.action.back")
        }
        actor.waitForIdleSync()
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
            repeat(current.childCount) { current.getChild(it)?.let { child -> visit(child)?.let { return it } } }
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
        error("Flutter backup action did not settle")
    }
}
