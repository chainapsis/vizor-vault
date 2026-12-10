package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import io.flutter.embedding.android.FlutterView

/** Public synthetic input through the real Flutter editor; no native session,
 * token, storage authority, channel response or render receipt is injected. */
internal class RecoveryInputUi(private val actor: Instrumentation, private val activity: Activity) {
    private var lastSubmitOrdinals: Pair<Int, Int>? = null
    init { CredentialUi(actor) } // Reuse the existing AX service flags.
    fun isVisible() = node("vault.recovery.input.screen") != null
    fun isComplete() = label("All 24 words entered.") != null
    fun invalidWords() = node("vault.recovery.input.restart") != null
    fun atPosition(position: Int) = label("Word $position of 24") != null
    fun suggestionVisible(slot: Int = 0) = node("vault.recovery.input.suggestion.$slot") != null
    fun awaitSuggestion() = await { suggestionVisible() }
    fun chooseSuggestion(slot: Int = 0) {
        val before = currentPosition()
        click("vault.recovery.input.suggestion.$slot")
        await { isComplete() || currentPosition() == before + 1 }
    }
    fun submitWord() {
        val before = awaitPosition()
        actor.runOnMainSync {
            val flutter = descendants(activity.window.decorView).filterIsInstance<FlutterView>().single()
            val connection = checkNotNull(flutter.onCreateInputConnection(EditorInfo()))
            check(connection.performEditorAction(EditorInfo.IME_ACTION_NEXT))
        }
        await {
            val complete = isComplete()
            val observed = currentPosition()
            val ready = complete || observed == before + 1 || label("Choose a matching word or keep typing.") != null
            if (ready) lastSubmitOrdinals = before to observed
            ready
        }
    }
    fun awaitVisible() = await { isVisible() }
    fun focus() = click("vault.recovery.input.word")
    fun typePrefix(value: String) {
        require(value.length <= 8 && value.all { it in 'a'..'z' })
        focus()
        await {
            var committed = false
            actor.runOnMainSync {
                val flutter = descendants(activity.window.decorView).filterIsInstance<FlutterView>().single()
                val info = EditorInfo()
                val connection = flutter.onCreateInputConnection(info) ?: return@runOnMainSync
                check(info.inputType and android.text.InputType.TYPE_MASK_VARIATION ==
                    android.text.InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD)
                check(info.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
                connection.beginBatchEdit()
                try {
                    connection.finishComposingText()
                    // Replace only the bounded current prefix through the same
                    // input boundary as an IME, without an empty Backspace key.
                    check(connection.deleteSurroundingText(8, 8))
                    check(connection.commitText(value, 1))
                    committed = true
                } finally { connection.endBatchEdit() }
            }
            committed
        }
        actor.waitForIdleSync()
        actor.uiAutomation.waitForIdle(100, 5_000)
    }
    fun enterWord(value: String) {
        check(!isComplete())
        val before = awaitPosition()
        typePrefix(value)
        submitWord()
        val complete = isComplete()
        val after = currentPosition()
        check(complete || after == before + 1) {
            "Public restoration ordinals: before=$before, after=$after, " +
                "submit=$lastSubmitOrdinals, complete=$complete"
        }
    }
    fun continueRestore() { await { isComplete() }; click("vault.recovery.input.continue") }
    fun restart() { await { invalidWords() }; click("vault.recovery.input.restart"); await { atPosition(1) && !invalidWords() } }
    fun previous() {
        val before = if (isComplete()) 25 else currentPosition()
        click("vault.recovery.input.previous")
        await { currentPosition() == before - 1 }
    }
    fun viewEntered() {
        val wasReview = node("vault.recovery.input.closeEntered") != null
        click(if (wasReview) "vault.recovery.input.closeEntered" else "vault.recovery.input.viewEntered")
        await(if (wasReview) "close entered sheet" else "open entered sheet") {
            (node("vault.recovery.input.closeEntered") != null) != wasReview
        }
    }
    fun editEntered(position: Int) {
        require(position in 1..24)
        click("vault.recovery.input.entered.${position - 1}")
        await { node("vault.recovery.input.closeEntered") == null && atPosition(position) }
    }
    fun back() = click("vault.action.back")
    fun valueIsHidden(): Boolean {
        val input = node("vault.recovery.input.word") ?: return true
        return input.text.isNullOrEmpty() && !input.isEditable &&
            input.actionList.none { it.id in setOf(AccessibilityNodeInfo.ACTION_SET_TEXT,
                AccessibilityNodeInfo.ACTION_COPY, AccessibilityNodeInfo.ACTION_CUT,
                AccessibilityNodeInfo.ACTION_PASTE, AccessibilityNodeInfo.ACTION_SET_SELECTION) }
    }
    private fun label(value: String) = find { it.contentDescription?.toString() == value || it.text?.toString() == value }
    private fun awaitPosition(): Int {
        // The screen can precede its token-bound editor; missing AX evidence is not word zero.
        var observed = 0
        await { observed = currentPosition(); observed in 1..24 }
        return observed
    }
    private fun currentPosition(): Int {
        val pattern = Regex("Word ([0-9]{1,2}) of 24")
        val item = find { pattern.matches(it.contentDescription?.toString().orEmpty()) ||
            pattern.matches(it.text?.toString().orEmpty()) } ?: return 0
        return pattern.matchEntire(item.contentDescription?.toString().orEmpty())?.groupValues?.get(1)?.toInt()
            ?: pattern.matchEntire(item.text?.toString().orEmpty())!!.groupValues[1].toInt()
    }
    private fun node(id: String) = find { it.viewIdResourceName == id }
    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun find(predicate: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (predicate(node)) return node
            repeat(node.childCount) { node.getChild(it)?.let { visit(it)?.let { return it } } }
            return null
        }
        val roots = listOfNotNull(actor.uiAutomation.rootInActiveWindow) +
            actor.uiAutomation.windows.mapNotNull { it.root }
        return roots.firstNotNullOfOrNull { root ->
            if (root.packageName?.toString() == actor.targetContext.packageName) visit(root) else null
        }
    }
    private fun click(id: String) {
        fun clickWithin(node: AccessibilityNodeInfo): Boolean {
            if (node.isVisibleToUser && node.isEnabled && node.isClickable &&
                node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true
            repeat(node.childCount) { node.getChild(it)?.let { if (clickWithin(it)) return true } }
            return false
        }
        await("click $id") {
            var node = node(id)
            if (node != null && clickWithin(node)) return@await true
            while (node != null) {
                if (node.isVisibleToUser && node.isEnabled && node.isClickable &&
                    node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return@await true
                node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
                node = node.parent
            }
            find { it.isScrollable && it.actionList.any { action -> action.id == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD } }
                ?.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            false
        }
        actor.waitForIdleSync()
    }
    private fun await(action: String = "state", predicate: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 15_000
        while (SystemClock.elapsedRealtime() < deadline) {
            if (predicate()) return
            SystemClock.sleep(25)
        }
        error("Flutter recovery input did not settle ($action); position=${currentPosition()}; " +
            "sheet=${node("vault.recovery.input.closeEntered") != null}; " +
            "input=${node("vault.recovery.input.word") != null}")
    }
}
