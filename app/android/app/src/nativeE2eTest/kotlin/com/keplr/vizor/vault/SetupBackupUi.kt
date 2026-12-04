package com.keplr.vizor.vault

import android.app.Instrumentation
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo

/** Real Flutter public controls; no native phase, proof, action or ACK is injected. */
internal class SetupBackupUi(private val actor: Instrumentation) {
    fun introductionVisible() = node(FlutterScreenId.SETUP_BACKUP_INTRODUCTION.value) != null
    fun exhaustedVisible() = node(FlutterScreenId.SETUP_BACKUP_EXHAUSTED.value) != null
    fun confirmedVisible() = node(FlutterScreenId.SETUP_BACKUP_CONFIRMED.value) != null
    fun savingVisible() = node("vault.setup.commit.busy") != null
    fun revealEnabled() = node(FlutterControlId.SETUP_BACKUP_REVEAL_WORDS.value)?.isEnabled == true
    fun saveEnabled() = node(FlutterControlId.SETUP_BACKUP_SAVE.value)?.isEnabled == true
    fun revealWords() { await { introductionVisible() }; click(FlutterControlId.SETUP_BACKUP_REVEAL_WORDS.value) }
    fun showWordsAgain() { await { exhaustedVisible() }; click(FlutterControlId.SETUP_BACKUP_SHOW_WORDS_AGAIN.value) }
    fun save() { await { confirmedVisible() }; click(FlutterControlId.SETUP_BACKUP_SAVE.value) }
    fun exit() {
        check(!savingVisible())
        if (exhaustedVisible()) {
            check(actor.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        } else {
            check(introductionVisible() || confirmedVisible())
            click(FlutterControlId.ACTION_BACK.value)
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
