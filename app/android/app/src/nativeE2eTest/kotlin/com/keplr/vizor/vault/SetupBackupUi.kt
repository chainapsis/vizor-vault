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
    fun quizReady() = node("vault.quizDisplay.ready") != null
    fun quizFeedback() = node("vault.quizDisplay.feedback") != null
    fun quizVisible() = node("vault.quizDisplay.setup") != null
    fun quizOptionNode(slot: Int): AccessibilityNodeInfo? {
        check(slot in 1..5)
        return node("vault.quizDisplay.option.$slot")
    }

    fun answerGeneratedQuiz(activity: E2EMainActivity, wrong: Boolean = false): Int {
        val selected = mainValue { activity.generatedQuizSelection(wrong) }
        choose(activity, selected.second + 1)
        return selected.first
    }

    fun choose(activity: E2EMainActivity, slot: Int) {
        check(slot in 1..5)
        await { quizReady() }
        val before = checkNotNull(mainValue(activity::setupDisplayMetadata))
        check(before["phase"] == "quizReady")
        click("vault.quizDisplay.option.$slot")
        // Options deliberately retain no enabled/disabled/result semantics.
        // Native revision changes only after feedback and actual advance cleanup.
        await {
            val after = mainValue(activity::setupDisplayMetadata)
            after != null && after["generation"] == before["generation"] &&
                (after["revision"] as Long) > (before["revision"] as Long) &&
                (quizReady() || confirmedVisible() || exhaustedVisible())
        }
    }

    private fun <T> mainValue(body: () -> T): T {
        var result: T? = null
        actor.runOnMainSync { result = body() }
        @Suppress("UNCHECKED_CAST") return result as T
    }
    fun exit() {
        check(!savingVisible())
        if (exhaustedVisible() || quizVisible()) {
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
