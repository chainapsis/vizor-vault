package com.keplr.vizor.vault

import android.app.Instrumentation
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo

/** Real Dart W controls and position-only semantics. No words, frames or raw trees leave RAM. */
internal class WordDisplayUi(private val actor: Instrumentation) {
    init {
        val info = actor.uiAutomation.serviceInfo
        info.flags = info.flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
        actor.uiAutomation.serviceInfo = info
    }
    fun isVisible() = listOf("done", "continue", "close").any { node("vault.wordDisplay.$it") != null }
    fun awaitVisible() = await { isVisible() }
    fun continueBackup() { click("vault.wordDisplay.continue") }
    fun hide() {
        click("vault.wordDisplay.done")
        await { !isVisible() }
    }
    fun back() {
        check(actor.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        actor.waitForIdleSync()
        await { !isVisible() }
    }
    fun assertPositionsOnly(): Int {
        awaitVisible()
        val seen = mutableSetOf<Int>()
        repeat(32) {
            for (position in 1..24) node("vault.wordDisplay.position.$position", visible = false)?.let { value ->
                val label = "Word $position"
                check(value.contentDescription?.toString() == label || value.text?.toString() == label)
                check(value.text == null || value.text?.toString() == label)
                check(value.hintText == null && !value.isEditable && value.childCount == 0)
                check(value.actionList.none { action -> action.id in setOf(
                    AccessibilityNodeInfo.ACTION_SET_TEXT, AccessibilityNodeInfo.ACTION_COPY,
                    AccessibilityNodeInfo.ACTION_CUT, AccessibilityNodeInfo.ACTION_PASTE) })
                seen += position
            }
            if (seen.size == 24) return seen.size
            scroll(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            actor.waitForIdleSync()
        }
        error("Word positions were not fully reachable")
    }
    private fun click(id: String) {
        await {
            var target = node(id, visible = false)
            while (target != null) {
                if (target.isVisibleToUser && target.isEnabled && target.isClickable &&
                    target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return@await true
                target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
                target = target.parent
            }
            scroll(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
            false
        }
        actor.waitForIdleSync()
    }
    private fun scroll(action: Int) = find { it.isScrollable && it.actionList.any { item -> item.id == action } }
        ?.performAction(action)
    private fun node(id: String, visible: Boolean = true) = find { it.viewIdResourceName == id && (!visible || it.isVisibleToUser) }
    private fun find(matches: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        val root = actor.uiAutomation.rootInActiveWindow ?: return null
        if (root.packageName?.toString() != actor.targetContext.packageName) return null
        fun visit(value: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (matches(value)) return value
            repeat(value.childCount) { value.getChild(it)?.let { child -> visit(child)?.let { return it } } }
            return null
        }
        return visit(root)
    }
    private fun await(ready: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 15_000
        while (SystemClock.elapsedRealtime() < deadline) {
            if (ready()) return
            SystemClock.sleep(25)
        }
        error("Flutter word-display action did not settle")
    }
}
